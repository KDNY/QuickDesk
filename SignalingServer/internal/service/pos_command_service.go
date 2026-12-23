package service

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"regexp"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"quickdesk/signaling/internal/models"

	"github.com/google/uuid"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

const (
	posDefaultLife = 10 * time.Minute
	posMinLife     = time.Minute
	// Nobody is watching any more when a command starts hours later.
	posMaxLife = time.Hour
	// How long the plan of an AI agent waits for an administrator.
	posPlanLife = time.Hour

	posMaxOpen       = 20 // per device
	posMaxParameters = 60 * 1024

	posTick       = time.Second
	posAskAgain   = 5 * time.Second  // it is running, or waits for a manager
	posRetry      = 15 * time.Second // the POS could not be reached
	posGiveUp     = 7 * 24 * time.Hour
	posLateMargin = 30 * time.Second // for a command that was just being saved
	posAskTimeout = 45 * time.Second // the device itself gives up after 30 seconds
)

var (
	ErrPosOff           = errors.New("POS commands are not set up on this server")
	ErrPosNoPos         = errors.New("this device has not reported a DialPOS Main POS")
	ErrPosSwitchedOff   = errors.New("remote commands are turned off on this POS")
	ErrPosStopping      = errors.New("an emergency stop is waiting for this POS to confirm it")
	ErrPosBusinessOff   = errors.New("this business is turned off")
	ErrPosBadCommand    = errors.New("the command is not valid")
	ErrPosTooMany       = errors.New("too many commands are waiting for this device")
	ErrPosCommandExists = errors.New("this command_id was already used for another command")
	ErrPosFinished      = errors.New("this command has already ended")
	ErrPosNotPlanned    = errors.New("this command is not waiting for approval")
	ErrPosDryRunSent    = errors.New("a dry run changes nothing and can't be cancelled")
	ErrPosBadAnswer     = errors.New("the POS gave an answer that can't be read")

	// From PosHost.AskHost.
	ErrPosNotDelivered = errors.New("the POS could not be reached")
	ErrPosNoAnswer     = errors.New("the POS did not answer")

	posAction    = regexp.MustCompile(`^[A-Za-z0-9._-]{1,100}$`)
	posCommandID = regexp.MustCompile(`^[A-Za-z0-9._:-]{8,100}$`)
)

// PosHost reaches the POS through the device's open connection to this server.
type PosHost interface {
	HostConnected(deviceID string) bool
	// AskHost hands a signed request to the POS and returns its answer.
	// ErrPosNotDelivered: the POS did not get it. Any other error: it may have.
	AskHost(ctx context.Context, deviceID, request string) (string, error)
}

// PosCommandService signs, queues, sends and records commands for the POS. It
// decides nothing the POS decides: permissions, the store's approval and
// whether a command makes sense are checked there.
//
// Two rules hold it together. Before every run it asks the POS for the status
// of that command, which shows the tablet's clock and whether it already ran.
// And a command whose end is not known is only asked about, never sent again.
type PosCommandService struct {
	db         *gorm.DB
	businesses *BusinessService
	signer     *PosCommandSigner // nil: off
	host       PosHost
	now        func() time.Time

	mu    sync.Mutex
	busy  map[uint]bool        // commands being worked on right now
	stops map[string]time.Time // device -> when its unconfirmed stop is sent again
}

func NewPosCommandService(db *gorm.DB, businesses *BusinessService, signer *PosCommandSigner, host PosHost) *PosCommandService {
	return &PosCommandService{db: db, businesses: businesses, signer: signer, host: host, now: time.Now, busy: map[uint]bool{}, stops: map[string]time.Time{}}
}

// Run works through the queue until ctx ends.
func (s *PosCommandService) Run(ctx context.Context) {
	if s.signer == nil {
		return
	}
	tick := time.NewTicker(posTick)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
			s.runDue(ctx)
		}
	}
}

// -----------------------------------------------------------------------
// What an administrator can ask for
// -----------------------------------------------------------------------

type PosCommandInput struct {
	CommandID  string // '' = a new one
	Action     string
	Parameters json.RawMessage
	DryRun     bool
	Agent      string        // the AI agent that wrote it, if any
	ExpiresIn  time.Duration // 0 = the default

	// Set for an AI agent. Whatever it asks for that would change something is
	// only planned: it runs once an administrator approves it.
	Key *models.PosAgentKey
	// The dry run of a planned command, for the person who decides.
	Test *models.PosCommand
}

// PosCommandBy is the signed-in administrator who asks.
type PosCommandBy struct {
	AdminID uint
	Name    string
	IP      string
}

// Create queues a command. The same command_id with the same command gives the
// command that is already there, so a caller may safely repeat a request.
func (s *PosCommandService) Create(ctx context.Context, deviceID string, in PosCommandInput, by PosCommandBy) (*models.PosCommand, error) {
	if s.signer == nil {
		return nil, ErrPosOff
	}
	parameters, err := posParameters(in.Parameters)
	if err != nil {
		return nil, err
	}
	switch {
	case in.CommandID == "":
		in.CommandID = uuid.NewString()
	case !posCommandID.MatchString(in.CommandID):
		return nil, fmt.Errorf("%w: command_id must be 8 to 100 letters, digits, dots, dashes, colons or underscores", ErrPosBadCommand)
	}
	if !posAction.MatchString(in.Action) {
		return nil, fmt.Errorf("%w: action is missing or has other characters than letters, digits, dots, dashes and underscores", ErrPosBadCommand)
	}
	if utf8.RuneCountInString(in.Agent) > 100 {
		return nil, fmt.Errorf("%w: agent is longer than 100 characters", ErrPosBadCommand)
	}
	if in.ExpiresIn == 0 {
		in.ExpiresIn = posDefaultLife
	}
	if in.ExpiresIn < posMinLife || in.ExpiresIn > posMaxLife {
		return nil, fmt.Errorf("%w: a command can wait 1 to 60 minutes", ErrPosBadCommand)
	}
	status, keyID := models.PosCommandQueued, uint(0)
	if in.Key != nil {
		keyID = in.Key.ID
		if !in.DryRun && !posReads[in.Action] {
			status, in.ExpiresIn = models.PosCommandPlanned, posPlanLife
		}
	}

	var row models.PosCommand
	err = s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		// Locked, so two requests at once can't both pass the checks below.
		var d models.Device
		if err := tx.Clauses(lockForUpdate()).Where("device_id = ?", deviceID).First(&d).Error; err != nil {
			return err
		}
		var same []models.PosCommand
		if err := tx.Where("command_id = ?", in.CommandID).Limit(1).Find(&same).Error; err != nil {
			return err
		}
		if len(same) == 1 {
			row = same[0]
			if row.DeviceID != deviceID || row.Action != in.Action || row.DryRun != in.DryRun || row.Parameters != parameters || row.AdminID != by.AdminID || row.AgentKeyID != keyID {
				return ErrPosCommandExists
			}
			return nil
		}
		if in.Key != nil {
			// Once more: a lot can happen since the call came in.
			if err := s.keyWorks(tx, keyID); err != nil {
				return err
			}
		}
		if err := s.takesCommands(&d); err != nil {
			return err
		}
		now := s.now()
		if status == models.PosCommandPlanned {
			// An agent that lost the answer asks again: one plan is enough.
			var plans []models.PosCommand
			if err := tx.Where("device_id = ? AND status = ?", deviceID, models.PosCommandPlanned).Find(&plans).Error; err != nil {
				return err
			}
			for _, r := range plans {
				if r.AgentKeyID == keyID && r.Action == in.Action && r.Parameters == parameters && now.Before(r.ExpiresAt) {
					row = r
					return nil
				}
			}
			mine := 0
			for _, r := range plans {
				if r.AgentKeyID == keyID {
					mine++
				}
			}
			if mine >= posMaxOpen {
				return ErrPosTooMany
			}
		} else if err := s.hasRoom(tx, deviceID, keyID); err != nil {
			return err
		}
		row = models.PosCommand{
			CommandID: in.CommandID, BusinessID: d.BusinessID, DeviceID: deviceID, RestaurantID: d.PosRestaurantID, PosDeviceID: d.PosDeviceID,
			Action: in.Action, DryRun: in.DryRun, Parameters: parameters, AdminID: by.AdminID, RequestedBy: by.Name, Agent: in.Agent, AgentKeyID: keyID,
			Status: status, ExpiresAt: now.Add(in.ExpiresIn), NextAt: now, CreatedAt: now,
		}
		if in.Test != nil && status == models.PosCommandPlanned {
			row.Message, row.Answer = in.Test.Message, in.Test.Answer
		}
		// Escaping can make it much longer than the parameters.
		run, err := runRequest(&row)
		if err != nil {
			return fmt.Errorf("%w: the command could not be written", ErrPosBadCommand)
		}
		run.IssuedAt, run.ExpiresAt = now.UnixMilli(), row.ExpiresAt.UnixMilli()
		if signed, err := s.signer.sign(run); err != nil {
			return err
		} else if len(signed) > posRequestMax {
			return fmt.Errorf("%w: parameters are too long", ErrPosBadCommand)
		}
		res := tx.Clauses(clause.OnConflict{DoNothing: true}).Create(&row)
		if res.Error != nil {
			return res.Error
		}
		if res.RowsAffected == 0 {
			return ErrPosCommandExists // the same id for another device, at the same moment
		}
		return s.audit(tx, "pos_command.create", &row, by.AdminID, by.Name, by.IP)
	})
	if err != nil {
		return nil, err
	}
	return &row, nil
}

// takesCommands tells why no command may go to this device now.
func (s *PosCommandService) takesCommands(d *models.Device) error {
	if d.PosDeviceID == "" || d.PosRestaurantID == "" {
		return ErrPosNoPos
	}
	if !d.PosRemoteCommands {
		return ErrPosSwitchedOff
	}
	if d.PosStopAt != nil {
		return ErrPosStopping
	}
	if b, ok := s.businesses.Get(d.BusinessID); !ok || !b.Status {
		return ErrPosBusinessOff
	}
	return nil
}

// hasRoom needs the device locked. keyID is the agent that wants the room for
// a question or a test, 0 for an administrator.
func (s *PosCommandService) hasRoom(tx *gorm.DB, deviceID string, keyID uint) error {
	var open, asked int64
	q := tx.Model(&models.PosCommand{}).Where("device_id = ? AND status IN ?", deviceID, models.PosCommandOpen).
		Where("NOT (status = ? AND signed_until < ?)", models.PosCommandSent, s.now().Add(-posClockError-posLateMargin)).Session(&gorm.Session{})
	if err := q.Count(&open).Error; err != nil {
		return err
	}
	if keyID != 0 {
		// An agent must not take the room an administrator needs.
		if err := q.Where("agent_key_id = ? AND approved_at IS NULL", keyID).Count(&asked).Error; err != nil {
			return err
		}
	}
	if open >= posMaxOpen || asked >= posAgentMaxOpen {
		return ErrPosTooMany
	}
	return nil
}

// Approve puts the plan of an AI agent into the queue, exactly as it was
// planned. From here on it is a command like any other: the POS still checks
// everything, and asks a manager of the store where it has to.
func (s *PosCommandService) Approve(ctx context.Context, commandID string, by PosCommandBy) (*models.PosCommand, error) {
	if s.signer == nil {
		return nil, ErrPosOff
	}
	row, err := s.Get(ctx, commandID)
	if err != nil {
		return nil, err
	}
	err = s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		// The device first, as everywhere.
		var d models.Device
		if err := tx.Clauses(lockForUpdate()).Where("device_id = ?", row.DeviceID).First(&d).Error; err != nil {
			return err
		}
		if err := tx.Clauses(lockForUpdate()).First(row, row.ID).Error; err != nil {
			return err
		}
		now := s.now()
		if row.Status != models.PosCommandPlanned || !now.Before(row.ExpiresAt) {
			return ErrPosNotPlanned
		}
		if err := s.keyWorks(tx, row.AgentKeyID); errors.Is(err, ErrPosKeyInvalid) {
			return fmt.Errorf("%w: the key it was made with no longer works", ErrPosNotPlanned)
		} else if err != nil {
			return err
		}
		if err := s.takesCommands(&d); err != nil {
			return err
		}
		if err := s.hasRoom(tx, row.DeviceID, 0); err != nil {
			return err
		}
		row.Status, row.ApprovedBy, row.ApprovedAt = models.PosCommandQueued, by.Name, &now
		row.ExpiresAt, row.NextAt = now.Add(posDefaultLife), now
		row.Message, row.Answer = "", "" // they were the dry run's
		if err := tx.Model(row).Select("status", "approved_by", "approved_at", "expires_at", "next_at", "message", "answer").Updates(row).Error; err != nil {
			return err
		}
		return s.audit(tx, "pos_command.approve", row, by.AdminID, by.Name, by.IP)
	})
	if err != nil {
		return nil, err
	}
	return row, nil
}

// Get returns gorm.ErrRecordNotFound for an unknown command.
func (s *PosCommandService) Get(ctx context.Context, commandID string) (*models.PosCommand, error) {
	var row models.PosCommand
	if err := s.db.WithContext(ctx).Where("command_id = ?", commandID).First(&row).Error; err != nil {
		return nil, err
	}
	return &row, nil
}

type PosCommandListParams struct {
	AfterID    uint
	Limit      int
	BusinessID uint
	DeviceID   string
	Status     string
	KeyID      uint // of a PosAgentKey
}

// List returns the newest commands first.
func (s *PosCommandService) List(ctx context.Context, p PosCommandListParams) ([]models.PosCommand, int64, error) {
	q := s.db.WithContext(ctx).Model(&models.PosCommand{})
	if p.BusinessID != 0 {
		q = q.Where("business_id = ?", p.BusinessID)
	}
	if p.DeviceID != "" {
		q = q.Where("device_id = ?", p.DeviceID)
	}
	if p.KeyID != 0 {
		q = q.Where("agent_key_id = ?", p.KeyID)
	}
	if p.Status != "" {
		q = q.Where("status = ?", p.Status)
	}
	var total int64
	if err := q.Session(&gorm.Session{}).Count(&total).Error; err != nil {
		return nil, 0, err
	}
	if p.AfterID > 0 {
		q = q.Where("id < ?", p.AfterID)
	}
	var rows []models.PosCommand
	err := q.Order("id DESC").Limit(p.Limit).Find(&rows).Error
	return rows, total, err
}

// Cancel makes sure a command never runs. A command that the POS may have is
// cancelled there: the row is then still open until the POS confirms it, or
// says that it had already run.
func (s *PosCommandService) Cancel(ctx context.Context, commandID string, by PosCommandBy) (*models.PosCommand, error) {
	return s.cancel(ctx, commandID, by, posAskTimeout)
}

// cancel waits at most this long for the POS to confirm it.
func (s *PosCommandService) cancel(ctx context.Context, commandID string, by PosCommandBy, wait time.Duration) (*models.PosCommand, error) {
	row, err := s.Get(ctx, commandID)
	if err != nil {
		return nil, err
	}
	err = s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		if err := tx.Clauses(lockForUpdate()).First(row, row.ID).Error; err != nil {
			return err
		}
		if row.FinishedAt != nil {
			return ErrPosFinished
		}
		if row.DryRun && row.Status != models.PosCommandQueued {
			return ErrPosDryRunSent
		}
		return s.cancelRow(tx, row, by)
	})
	if err != nil {
		return nil, err
	}
	if row.FinishedAt == nil && s.signer != nil {
		// At once, and not through the queue, which may be waiting for this very
		// command. If it fails, the queue tries again.
		s.askCancel(context.WithoutCancel(ctx), row, wait)
	}
	return s.Get(ctx, commandID)
}

func (s *PosCommandService) cancelRow(tx *gorm.DB, row *models.PosCommand, by PosCommandBy) error {
	if err := s.audit(tx, "pos_command.cancel", row, by.AdminID, by.Name, by.IP); err != nil {
		return err
	}
	if row.Status == models.PosCommandQueued || row.Status == models.PosCommandPlanned {
		return s.finishIn(tx, row, posEnd{Status: models.PosCommandCancelled, Message: "Cancelled before it was sent."})
	}
	row.CancelBy, row.NextAt = by.Name, s.now()
	return tx.Model(row).Select("cancel_by", "next_at").Updates(row).Error
}

// Stop is the emergency stop for one tablet: nothing more is sent from the
// queue, and the POS refuses every command until an admin of the restaurant
// turns commands on again at the tablet. An error means that the POS has not
// confirmed it yet: the stop is kept, and until the POS confirms it the server
// repeats it and takes no new commands for this tablet.
func (s *PosCommandService) Stop(ctx context.Context, deviceID string, by PosCommandBy) error {
	s.holdStop(deviceID, posAskTimeout) // sent below, not by the queue as well
	var d models.Device
	err := s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		if err := tx.Clauses(lockForUpdate()).Where("device_id = ?", deviceID).First(&d).Error; err != nil {
			return err
		}
		if d.PosDeviceID == "" {
			return ErrPosNoPos
		}
		at := s.now().Truncate(time.Microsecond) // as the database keeps it
		d.PosStopAt, d.PosStopBy = &at, by.Name
		if err := tx.Model(&d).Select("pos_stop_at", "pos_stop_by").Updates(&models.Device{PosStopAt: &at, PosStopBy: by.Name}).Error; err != nil {
			return err
		}
		if err := tx.Create(&models.AuditLog{
			AdminID: by.AdminID, AdminUsername: by.Name, Action: "pos_command.stop", ResourceType: "device", ResourceID: deviceID,
			Details: posDetails(map[string]interface{}{"business_id": d.BusinessID, "restaurant_id": d.PosRestaurantID, "pos_device_id": d.PosDeviceID}),
			IP:      by.IP, CreatedAt: s.now(),
		}).Error; err != nil {
			return err
		}
		var rows []models.PosCommand
		if err := tx.Clauses(lockForUpdate()).Where("device_id = ? AND (status IN ? OR status = ?)", deviceID, models.PosCommandOpen, models.PosCommandPlanned).Order("id").Find(&rows).Error; err != nil {
			return err
		}
		for i := range rows {
			if rows[i].DryRun && rows[i].Status != models.PosCommandQueued {
				continue
			}
			if err := s.cancelRow(tx, &rows[i], by); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return err
	}
	return s.askStop(context.WithoutCancel(ctx), &d)
}

// askStop sends the stop that is stored with the device, and forgets it once
// the POS confirms it.
func (s *PosCommandService) askStop(ctx context.Context, d *models.Device) error {
	defer s.holdStop(d.DeviceID, posRetry)
	a, err := s.askDevice(ctx, d, "stop", d.PosStopBy)
	if err != nil {
		return err
	}
	// Nothing else counts, not even OFF: that ends as soon as somebody turns
	// commands on, or DialPOS gets a build with the key.
	if !a.Stopped {
		return fmt.Errorf("%w: %q", ErrPosBadAnswer, posCode(a.Error))
	}
	// Only this stop, not a newer one.
	return s.db.WithContext(ctx).Model(&models.Device{}).Where("device_id = ? AND pos_stop_at = ?", d.DeviceID, d.PosStopAt).
		Updates(map[string]interface{}{"pos_stop_at": nil, "pos_stop_by": ""}).Error
}

// repeatStops sends the stops again that no POS has confirmed.
func (s *PosCommandService) repeatStops(ctx context.Context, wg *sync.WaitGroup) {
	var devices []models.Device
	if err := s.db.WithContext(ctx).Where("pos_stop_at IS NOT NULL AND pos_device_id <> ''").Find(&devices).Error; err != nil {
		log.Printf("[pos-command] stop lookup failed: %v", err)
		return
	}
	for i := range devices {
		d := &devices[i]
		if !s.host.HostConnected(d.DeviceID) || !s.stopDue(d.DeviceID) {
			continue
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			if err := s.askStop(ctx, d); err != nil {
				log.Printf("[pos-command] stop of device %s not confirmed: %v", d.DeviceID, err)
			}
		}()
	}
}

func (s *PosCommandService) stopDue(deviceID string) bool {
	s.mu.Lock()
	due := !s.now().Before(s.stops[deviceID])
	s.mu.Unlock()
	if due {
		s.holdStop(deviceID, posAskTimeout)
	}
	return due
}

func (s *PosCommandService) holdStop(deviceID string, wait time.Duration) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.stops[deviceID] = s.now().Add(wait)
}

// Catalog returns the commands the POS on this device knows, as the POS
// describes them.
func (s *PosCommandService) Catalog(ctx context.Context, deviceID, requestedBy string) (json.RawMessage, error) {
	var d models.Device
	if err := s.db.WithContext(ctx).Where("device_id = ?", deviceID).First(&d).Error; err != nil {
		return nil, err
	}
	a, err := s.askDevice(ctx, &d, "list_commands", requestedBy)
	if err != nil {
		return nil, err
	}
	if len(a.Commands) == 0 {
		return nil, fmt.Errorf("%w: %q", ErrPosBadAnswer, posCode(a.Error))
	}
	return a.raw, nil
}

func (s *PosCommandService) askDevice(ctx context.Context, d *models.Device, request, requestedBy string) (posAnswer, error) {
	if s.signer == nil {
		return posAnswer{}, ErrPosOff
	}
	if d.PosDeviceID == "" {
		return posAnswer{}, ErrPosNoPos
	}
	return s.ask(ctx, d.DeviceID, posRequest{Request: request, DeviceID: d.PosDeviceID, RequestedBy: requestedBy}, s.now().Add(posRequestLife))
}

// -----------------------------------------------------------------------
// The queue
// -----------------------------------------------------------------------

// runDue starts the next step of every command that is due, and returns at once.
func (s *PosCommandService) runDue(ctx context.Context) *sync.WaitGroup {
	var wg sync.WaitGroup
	s.repeatStops(ctx, &wg)
	s.dropOldPlans(ctx)
	var rows []models.PosCommand
	// Without the answers: they can be long, and nothing here needs them.
	if err := s.db.WithContext(ctx).Omit("answer").Where("status IN ?", models.PosCommandOpen).Order("COALESCE(approved_at, created_at), id").Find(&rows).Error; err != nil {
		log.Printf("[pos-command] queue lookup failed: %v", err)
		return &wg
	}
	now := s.now()
	notFirst := map[string]bool{}
	for i := range rows {
		row := &rows[i]
		// In order: a later price must not be overwritten by an earlier one. A
		// command that waits for a manager holds up nothing, and neither does
		// one that is too old to start, however long its end stays unknown.
		behind := notFirst[row.DeviceID]
		tooOld := row.Status == models.PosCommandSent && row.SignedUntil != nil && now.After(row.SignedUntil.Add(posClockError+posLateMargin))
		if row.Status != models.PosCommandWaiting && !tooOld {
			notFirst[row.DeviceID] = true
		}
		switch {
		case row.Status == models.PosCommandQueued && !now.Before(row.ExpiresAt):
			s.finish(ctx, row, posEnd{Status: models.PosCommandExpired, Message: "The POS could not be reached in time. The command did not run."})
			continue
		case row.Status != models.PosCommandQueued && now.After(row.ExpiresAt.Add(posGiveUp)):
			s.finish(ctx, row, posEnd{Status: models.PosCommandUnknown, Message: "The tablet never told how this ended. Look at the command history on the tablet."})
			continue
		case row.Status == models.PosCommandQueued && behind, now.Before(row.NextAt), !s.host.HostConnected(row.DeviceID), !s.claim(row.ID):
			continue
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			defer s.release(row.ID)
			s.step(ctx, row)
		}()
	}
	return &wg
}

// dropOldPlans ends the plans that nobody approved in time.
func (s *PosCommandService) dropOldPlans(ctx context.Context) {
	var rows []models.PosCommand
	if err := s.db.WithContext(ctx).Omit("answer").Where("status = ? AND expires_at <= ?", models.PosCommandPlanned, s.now()).Find(&rows).Error; err != nil {
		log.Printf("[pos-command] plan lookup failed: %v", err)
		return
	}
	for i := range rows {
		s.finish(ctx, &rows[i], posEnd{Status: models.PosCommandExpired, Message: "Nobody at KDNY approved it in time. The command did not run."})
	}
}

func (s *PosCommandService) claim(id uint) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.busy[id] {
		return false
	}
	s.busy[id] = true
	return true
}

func (s *PosCommandService) release(id uint) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.busy, id)
}

func (s *PosCommandService) step(ctx context.Context, row *models.PosCommand) {
	if row.CancelBy != "" {
		s.askCancel(ctx, row, posAskTimeout)
		return
	}
	if row.Status == models.PosCommandQueued {
		why, err := s.moved(ctx, row)
		if err != nil {
			log.Printf("[pos-command] could not look up the device of %s: %v", row.CommandID, err)
			return
		}
		if why != "" {
			s.finish(ctx, row, posEnd{Status: models.PosCommandRejected, Error: "DEVICE_CHANGED", Message: why})
			return
		}
	}
	asked := s.now()
	a, err := s.ask(ctx, row.DeviceID, posRequest{
		Request: "status", DeviceID: row.PosDeviceID, CommandID: row.CommandID, RequestedBy: row.RequestedBy, Agent: row.Agent,
	}, asked.Add(posRequestLife))
	switch {
	case err != nil:
		s.later(ctx, row, posRetry)
	case !a.refused():
		s.known(ctx, row, a, false)
	case row.Status == models.PosCommandQueued:
		s.start(ctx, row, a, asked)
	case a.Error == "NOT_FOUND" && row.DryRun:
		s.finish(ctx, row, posEnd{Status: models.PosCommandUnknown, Message: "The tablet did not answer. A dry run changes nothing."})
	case a.Error == "NOT_FOUND" && row.SignedUntil != nil && a.time().After(row.SignedUntil.Add(posLateMargin)):
		// By the tablet's own clock, which is the one that lets a command start.
		s.finish(ctx, row, posEnd{Status: models.PosCommandExpired, Message: "The command reached the tablet too late and did not run."})
	default:
		s.later(ctx, row, posAskAgain)
	}
}

// start sends the command. a is the tablet's answer to the question before it.
func (s *PosCommandService) start(ctx context.Context, row *models.PosCommand, a posAnswer, asked time.Time) {
	now, since := s.now(), row.CreatedAt
	if row.ApprovedAt != nil {
		since = *row.ApprovedAt
	}
	switch {
	case a.time().Before(asked.Add(-posClockError)) || a.time().After(now.Add(posClockError)):
		// A slow tablet would let an old request start later.
		s.finish(ctx, row, posEnd{Status: models.PosCommandRejected, Error: "WRONG_CLOCK",
			Message: fmt.Sprintf("The tablet's clock is wrong: it shows %s and it is %s. The command was not sent.", utc(a.time()), utc(now))})
		return
	case a.Error == "EXPIRED" && now.Before(since.Add(posClockError+posLateMargin)):
		// The clock is right, so commands were turned on a moment ago by a tablet
		// that is a little fast. That passes.
		s.later(ctx, row, posRetry)
		return
	case a.Error != "NOT_FOUND":
		s.finish(ctx, row, posEnd{Status: models.PosCommandRejected, Error: a.Error, Message: a.Message, Answer: a.raw})
		return
	}

	until := now.Add(posRequestLife)
	if row.ExpiresAt.Before(until) {
		until = row.ExpiresAt
	}
	if !now.Before(until) {
		return // the queue ends it
	}
	run, err := runRequest(row)
	if err != nil {
		s.finish(ctx, row, posEnd{Status: models.PosCommandRejected, Error: "MALFORMED", Message: "The command could not be written."})
		return
	}
	// Written down before it is sent: after a crash the server only asks.
	res := s.db.WithContext(ctx).Model(row).Where("status = ? AND cancel_by = ''", models.PosCommandQueued).
		Select("status", "signed_until", "next_at").
		Updates(&models.PosCommand{Status: models.PosCommandSent, SignedUntil: &until, NextAt: now})
	if res.Error != nil {
		log.Printf("[pos-command] could not record the sending of %s: %v", row.CommandID, res.Error)
		return
	}
	if res.RowsAffected == 0 {
		return // cancelled a moment ago
	}
	row.Status, row.SignedUntil = models.PosCommandSent, &until

	a, err = s.ask(ctx, row.DeviceID, run, until)
	switch {
	case errors.Is(err, ErrPosNotDelivered):
		// Not when it was cancelled meanwhile: the queue then settles it with the POS.
		if err := s.db.WithContext(ctx).Model(row).Where("status = ? AND cancel_by = ''", models.PosCommandSent).
			Select("status", "next_at").
			Updates(&models.PosCommand{Status: models.PosCommandQueued, NextAt: s.now().Add(posRetry)}).Error; err != nil {
			log.Printf("[pos-command] could not queue %s again: %v", row.CommandID, err)
		}
	case err != nil:
		s.later(ctx, row, 0)
	default:
		s.known(ctx, row, a, true)
	}
}

// runRequest is the request that runs the command, still without its times.
func runRequest(row *models.PosCommand) (posRequest, error) {
	command, err := json.Marshal(map[string]interface{}{
		"schema_version": "1.0", "command_id": row.CommandID, "restaurant_id": row.RestaurantID, "action": row.Action,
		"parameters": json.RawMessage(row.Parameters),
	})
	request := "run"
	if row.DryRun {
		request = "dry_run"
	}
	return posRequest{Request: request, DeviceID: row.PosDeviceID, RequestedBy: row.RequestedBy, Agent: row.Agent, Command: string(command)}, err
}

// known handles what the POS says about the command itself. direct: the answer
// to the command, and not to a question about it.
func (s *PosCommandService) known(ctx context.Context, row *models.PosCommand, a posAnswer, direct bool) {
	end := posEnd{Error: a.Error, Message: a.Message, Answer: a.raw}
	switch {
	case a.CommandID != "" && a.CommandID != row.CommandID, a.CommandID == "" && !direct:
		s.later(ctx, row, posRetry) // not about this command
		return
	case a.Waiting:
		s.waiting(ctx, row, a)
		return
	case a.Status == "SUCCEEDED", a.Status == "VALIDATED" && row.DryRun:
		end.Status = models.PosCommandSucceeded
	case a.Status == "CANCELLED":
		end.Status = models.PosCommandCancelled
	case a.Status == "REJECTED", a.Status == "FAILED":
		end.Status = models.PosCommandRejected
	case a.Status == "APPROVAL_REQUIRED" && direct:
		end.Status = models.PosCommandRejected
	case a.Status == "APPROVAL_REQUIRED" && row.SignedUntil != nil && s.now().After(row.SignedUntil.Add(posClockError+posLateMargin)):
		end = posEnd{Status: models.PosCommandExpired, Error: a.Error, Message: "No manager approved it in time. The command did not run.", Answer: a.raw}
	case a.Status == "APPROVAL_REQUIRED":
		// Dropped by a restart, for one. Ended only later, because an approval
		// given a moment ago may still be at work.
		a.Message = "The tablet no longer asks a manager for this."
		s.waiting(ctx, row, a)
		return
	default:
		s.later(ctx, row, posAskAgain)
		return
	}
	s.finish(ctx, row, end)
}

func (s *PosCommandService) waiting(ctx context.Context, row *models.PosCommand, a posAnswer) {
	err := s.db.WithContext(ctx).Model(row).Where("status IN ?", models.PosCommandOpen).
		Select("status", "error_code", "message", "answer", "next_at").
		Updates(&models.PosCommand{
			Status: models.PosCommandWaiting, ErrorCode: posCode(a.Error), Message: a.Message, Answer: string(a.raw), NextAt: s.now().Add(posAskAgain),
		}).Error
	if err != nil {
		log.Printf("[pos-command] could not update %s: %v", row.CommandID, err)
	}
}

func (s *PosCommandService) askCancel(ctx context.Context, row *models.PosCommand, wait time.Duration) {
	limited, done := context.WithTimeout(ctx, wait)
	a, err := s.ask(limited, row.DeviceID, posRequest{
		Request: "cancel", DeviceID: row.PosDeviceID, CommandID: row.CommandID, RequestedBy: row.CancelBy,
	}, s.now().Add(posRequestLife))
	done()
	switch {
	case err != nil || a.refused() || a.CommandID != row.CommandID || a.Cancelled == nil:
		s.later(ctx, row, posRetry)
	case *a.Cancelled:
		s.finish(ctx, row, posEnd{Status: models.PosCommandCancelled, Message: "Cancelled. The command did not run."})
	default:
		// It had already ended. From here on the queue asks how.
		err := s.db.WithContext(ctx).Model(row).Where("status IN ?", models.PosCommandOpen).
			Select("cancel_by", "next_at").Updates(&models.PosCommand{NextAt: s.now()}).Error
		if err != nil {
			log.Printf("[pos-command] could not update %s: %v", row.CommandID, err)
		}
	}
}

// moved tells why a queued command may no longer be sent to its device.
func (s *PosCommandService) moved(ctx context.Context, row *models.PosCommand) (string, error) {
	var found []models.Device
	if err := s.db.WithContext(ctx).Where("device_id = ?", row.DeviceID).Limit(1).Find(&found).Error; err != nil {
		return "", err
	}
	if len(found) == 0 || found[0].BusinessID != row.BusinessID {
		return "The device was removed or moved to another business.", nil
	}
	if found[0].PosDeviceID != row.PosDeviceID || found[0].PosRestaurantID != row.RestaurantID {
		return "The device now reports another POS.", nil
	}
	return "", nil
}

func (s *PosCommandService) later(ctx context.Context, row *models.PosCommand, wait time.Duration) {
	err := s.db.WithContext(ctx).Model(row).Select("next_at").Updates(&models.PosCommand{NextAt: s.now().Add(wait)}).Error
	if err != nil {
		log.Printf("[pos-command] could not update %s: %v", row.CommandID, err)
	}
}

// posEnd is how a command ended.
type posEnd struct {
	Status  models.PosCommandStatus
	Error   string
	Message string
	Answer  json.RawMessage
}

func (s *PosCommandService) finish(ctx context.Context, row *models.PosCommand, end posEnd) {
	err := s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		return s.finishIn(tx, row, end)
	})
	if err != nil {
		log.Printf("[pos-command] could not finish %s: %v", row.CommandID, err)
	}
}

// finishIn does nothing when the command had already ended: the first end stays.
func (s *PosCommandService) finishIn(tx *gorm.DB, row *models.PosCommand, end posEnd) error {
	at := s.now()
	open := tx.Model(&models.PosCommand{}).Where("id = ? AND status IN ?", row.ID, models.PosCommandOpen)
	if row.Status == models.PosCommandQueued || row.Status == models.PosCommandPlanned {
		// Decided while nothing had been sent; only true while that is so.
		open = tx.Model(&models.PosCommand{}).Where("id = ? AND status = ?", row.ID, row.Status)
	}
	res := open.Select("status", "error_code", "message", "answer", "finished_at").Updates(&models.PosCommand{
		Status: end.Status, ErrorCode: posCode(end.Error), Message: end.Message, Answer: string(end.Answer), FinishedAt: &at,
	})
	if res.Error != nil || res.RowsAffected == 0 {
		return res.Error
	}
	row.Status, row.ErrorCode, row.FinishedAt = end.Status, posCode(end.Error), &at
	return s.audit(tx, "pos_command.end", row, row.AdminID, row.RequestedBy, "")
}

// audit keeps who, what and where, but not the contents of a command.
func (s *PosCommandService) audit(tx *gorm.DB, action string, row *models.PosCommand, adminID uint, name, ip string) error {
	return tx.Create(&models.AuditLog{
		AdminID: adminID, AdminUsername: name, Action: action, ResourceType: "pos_command", ResourceID: row.CommandID,
		Details: posDetails(map[string]interface{}{
			"device_id": row.DeviceID, "business_id": row.BusinessID, "restaurant_id": row.RestaurantID, "pos_device_id": row.PosDeviceID,
			"action": row.Action, "dry_run": row.DryRun, "requested_by": row.RequestedBy, "agent": row.Agent, "agent_key_id": row.AgentKeyID, "approved_by": row.ApprovedBy, "status": row.Status, "error": row.ErrorCode,
		}),
		IP: ip, CreatedAt: s.now(),
	}).Error
}

func posDetails(v map[string]interface{}) string {
	b, _ := json.Marshal(v)
	return string(b)
}

// -----------------------------------------------------------------------
// One question to the POS
// -----------------------------------------------------------------------

// posAnswer is what the POS says. It is not signed: another app on the tablet
// could have written it, so nothing here gives any right.
type posAnswer struct {
	CommandID  string          `json:"command_id"`
	Status     string          `json:"status"`
	Error      string          `json:"error"`
	Message    string          `json:"message"`
	Waiting    bool            `json:"waiting"`
	Cancelled  *bool           `json:"cancelled"`
	Stopped    bool            `json:"stopped"`
	Commands   json.RawMessage `json:"commands"`
	TabletTime int64           `json:"tablet_time"`

	raw json.RawMessage
}

// refused: the POS turned the question away. It says nothing about the command,
// except that the tablet doesn't know it (NOT_FOUND).
func (a posAnswer) refused() bool   { return a.TabletTime != 0 }
func (a posAnswer) time() time.Time { return time.UnixMilli(a.TabletTime) }

func (s *PosCommandService) ask(ctx context.Context, deviceID string, r posRequest, until time.Time) (posAnswer, error) {
	r.IssuedAt, r.ExpiresAt = s.now().UnixMilli(), until.UnixMilli()
	request, err := s.signer.sign(r)
	if err != nil {
		return posAnswer{}, err
	}
	if len(request) > posRequestMax {
		return posAnswer{}, ErrPosNotDelivered
	}
	ctx, cancel := context.WithTimeout(ctx, posAskTimeout)
	defer cancel()
	text, err := s.host.AskHost(ctx, deviceID, request)
	if err != nil {
		return posAnswer{}, err
	}
	var a posAnswer
	if err := json.Unmarshal([]byte(text), &a); err != nil {
		return posAnswer{}, ErrPosBadAnswer
	}
	a.raw = json.RawMessage(text)
	return a, nil
}

func posParameters(raw json.RawMessage) (string, error) {
	if len(raw) == 0 {
		return "{}", nil
	}
	var out bytes.Buffer
	if err := json.Compact(&out, raw); err != nil || out.Len() == 0 || out.Bytes()[0] != '{' {
		return "", fmt.Errorf("%w: parameters must be an object", ErrPosBadCommand)
	}
	if out.Len() > posMaxParameters {
		return "", fmt.Errorf("%w: parameters are too long", ErrPosBadCommand)
	}
	return out.String(), nil
}

// posCode fits an error code from the POS into its column.
func posCode(code string) string {
	code = strings.ToValidUTF8(strings.ReplaceAll(code, "\x00", ""), "")
	if r := []rune(code); len(r) > 50 {
		return string(r[:50])
	}
	return code
}

func utc(t time.Time) string { return t.UTC().Format("2006-01-02 15:04 UTC") }
