package service

import (
	"context"
	"crypto/rand"
	_ "embed"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"strings"
	"time"

	"quickdesk/signaling/internal/models"

	"gorm.io/gorm"
)

const (
	posAgentKeyPrefix  = "dpmcp_"
	posAgentKeyDays    = 90
	posAgentKeyMaxDays = 365
	posAgentNameMax    = 40
	posAgentPerMinute  = 60 // tool calls with one key
	posAgentMaxOpen    = 5  // questions and tests of one key at the same time

	// How long an agent's call waits for the POS. Proxies and AI clients give up
	// on a silent request; nginx by default after 60 seconds, ours maybe sooner.
	posAgentWait = 20 * time.Second
	posAgentLook = 300 * time.Millisecond
)

var (
	ErrPosKeyInvalid = errors.New("this key is unknown, expired or revoked")
	ErrPosAgentBusy  = errors.New("too many calls with this key; wait a minute")
)

// PosTool is one command an AI agent may use, in the form the POS itself
// describes its commands.
type PosTool struct {
	Action        string          `json:"action"`
	Title         string          `json:"title"`
	Group         string          `json:"group"`
	ChangesData   bool            `json:"changes_data"`
	StoreApproval bool            `json:"store_approval"`
	Parameters    json.RawMessage `json:"parameters"`
}

//go:embed pos_tools.json
var posToolsJSON []byte

// PosTools are the commands agents get. The list is part of the server and is
// not asked from the POS: what a tablet says is not signed, and whether a
// command only reads decides whether a person has to approve it.
var PosTools = func() (tools []PosTool) {
	if err := json.Unmarshal(posToolsJSON, &tools); err != nil {
		panic("pos_tools.json: " + err.Error())
	}
	return tools
}()

// posReads are the actions that change nothing. An unknown action is not in it,
// so an agent can only plan it.
var posReads = func() map[string]bool {
	reads := map[string]bool{}
	for _, t := range PosTools {
		reads[t.Action] = !t.ChangesData
	}
	return reads
}()

func posReadNames() (names []string) {
	for name, reads := range posReads {
		if reads {
			names = append(names, name)
		}
	}
	return names
}

// FindPosTool knows an unknown action as one that changes data.
func FindPosTool(action string) (PosTool, bool) {
	for _, t := range PosTools {
		if t.Action == action {
			return t, true
		}
	}
	return PosTool{Action: action, ChangesData: true}, false
}

// RunForAgent does what an agent asks for as far as an agent may: it reads, or
// tests a change and then plans it. Look at the status of the result: the
// command may have been refused, or still be open.
func (s *PosCommandService) RunForAgent(ctx context.Context, k *models.PosAgentKey, action string, parameters json.RawMessage, dryRun bool, by PosCommandBy) (*models.PosCommand, error) {
	if !s.host.HostConnected(k.DeviceID) {
		return nil, ErrPosNotDelivered // and don't leave a question behind that nobody reads
	}
	in := PosCommandInput{Action: action, Parameters: parameters, DryRun: dryRun || !posReads[action], Agent: k.Name, ExpiresIn: posMinLife, Key: k}
	row, err := s.Create(ctx, k.DeviceID, in, by)
	if err != nil {
		return nil, err
	}
	if row, err = s.await(ctx, row); err != nil || !in.DryRun {
		return row, err
	}
	if row.FinishedAt == nil {
		return nil, ErrPosNoAnswer // a test that comes later is worth nothing
	}
	if dryRun || row.Status != models.PosCommandSucceeded {
		return row, nil
	}
	in.DryRun, in.Test = false, row
	return s.Create(ctx, k.DeviceID, in, by)
}

// await gives the command back when it has ended, or when an agent has waited
// long enough.
func (s *PosCommandService) await(ctx context.Context, row *models.PosCommand) (*models.PosCommand, error) {
	ctx, cancel := context.WithTimeout(ctx, posAgentWait)
	defer cancel()
	look := time.NewTicker(posAgentLook)
	defer look.Stop()
	for row.FinishedAt == nil && row.Status != models.PosCommandWaiting {
		select {
		case <-ctx.Done():
			return row, nil
		case <-look.C:
		}
		now, err := s.Get(ctx, row.CommandID)
		if ctx.Err() != nil {
			return row, nil
		}
		if err != nil {
			return nil, err
		}
		row = now
	}
	return row, nil
}

// GetForAgent finds only what was asked for with the same key.
func (s *PosCommandService) GetForAgent(ctx context.Context, k *models.PosAgentKey, commandID string) (*models.PosCommand, error) {
	row, err := s.Get(ctx, commandID)
	if err == nil && row.AgentKeyID != k.ID {
		return nil, gorm.ErrRecordNotFound
	}
	return row, err
}

// CancelForAgent cancels only what was asked for with the same key.
func (s *PosCommandService) CancelForAgent(ctx context.Context, k *models.PosAgentKey, commandID string, by PosCommandBy) (*models.PosCommand, error) {
	if _, err := s.GetForAgent(ctx, k, commandID); err != nil {
		return nil, err
	}
	by.Name += " via " + k.Name // the agent did it, not the person
	return s.cancel(ctx, commandID, by, posAgentWait)
}

// -----------------------------------------------------------------------
// Keys
// -----------------------------------------------------------------------

// keyWorks returns ErrPosKeyInvalid once the key is revoked or too old, the
// person behind it is no longer an active super admin, or the device has
// another POS or business. Asked every time, so all of it takes effect at once.
func (s *PosCommandService) keyWorks(tx *gorm.DB, id uint) error {
	var works int64
	err := tx.Table("pos_agent_keys k").
		Joins("JOIN admin_users a ON a.id = k.admin_id AND a.status AND a.role = ?", models.RoleSuperAdmin).
		Joins("JOIN devices d ON d.device_id = k.device_id AND d.business_id = k.business_id AND d.pos_restaurant_id = k.restaurant_id AND d.pos_device_id = k.pos_device_id").
		Where("k.id = ? AND k.revoked_at IS NULL AND k.expires_at > ?", id, s.now()).Count(&works).Error
	if err == nil && works == 0 {
		return ErrPosKeyInvalid
	}
	return err
}

type PosAgentKeyService struct {
	db       *gorm.DB
	commands *PosCommandService
	limits   *RateLimitService
}

func NewPosAgentKeyService(db *gorm.DB, commands *PosCommandService, limits *RateLimitService) *PosAgentKeyService {
	return &PosAgentKeyService{db: db, commands: commands, limits: limits}
}

// Create makes a key for the POS that is on the device now. The key is
// returned this once.
func (s *PosAgentKeyService) Create(ctx context.Context, deviceID, name string, days int, by PosCommandBy) (*models.PosAgentKey, string, error) {
	return s.create(ctx, deviceID, name, days, false, by)
}

func (s *PosAgentKeyService) create(ctx context.Context, deviceID, name string, days int, chat bool, by PosCommandBy) (*models.PosAgentKey, string, error) {
	if s.commands.signer == nil {
		return nil, "", ErrPosOff
	}
	name = cleanStationName(name)
	if name == "" || len([]rune(name)) > posAgentNameMax {
		return nil, "", fmt.Errorf("%w: name must be 1 to %d characters", ErrPosBadCommand, posAgentNameMax)
	}
	if !chat && strings.EqualFold(name, posChatName) {
		return nil, "", fmt.Errorf("%w: this name is taken", ErrPosBadCommand)
	}
	if days == 0 {
		days = posAgentKeyDays
	}
	if days < 1 || days > posAgentKeyMaxDays {
		return nil, "", fmt.Errorf("%w: a key can work 1 to %d days", ErrPosBadCommand, posAgentKeyMaxDays)
	}
	secret := make([]byte, 32)
	if _, err := rand.Read(secret); err != nil {
		return nil, "", err
	}
	key := posAgentKeyPrefix + base64.RawURLEncoding.EncodeToString(secret)
	var row models.PosAgentKey
	err := s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		var d models.Device
		if err := tx.Where("device_id = ?", deviceID).First(&d).Error; err != nil {
			return err
		}
		if d.PosDeviceID == "" || d.PosRestaurantID == "" {
			return ErrPosNoPos
		}
		now := s.commands.now()
		row = models.PosAgentKey{
			Name: name, KeyHash: hashKey(key), Last4: key[len(key)-4:], Chat: chat, AdminID: by.AdminID, AdminName: by.Name,
			BusinessID: d.BusinessID, DeviceID: deviceID, RestaurantID: d.PosRestaurantID, PosDeviceID: d.PosDeviceID, CreatedAt: now, ExpiresAt: now.AddDate(0, 0, days),
		}
		if err := tx.Create(&row).Error; err != nil {
			return err
		}
		if chat {
			return nil // the question is recorded
		}
		return s.audit(tx, "pos_agent_key.create", &row, by)
	})
	if err != nil {
		return nil, "", err
	}
	return &row, key, nil
}

func (s *PosAgentKeyService) List(ctx context.Context) ([]models.PosAgentKey, error) {
	var rows []models.PosAgentKey
	err := s.db.WithContext(ctx).Where("NOT chat").Order("id DESC").Find(&rows).Error
	return rows, err
}

// Revoke ends a key for good, and the plans made with it that nobody has
// approved. Revoking it again changes nothing.
func (s *PosAgentKeyService) Revoke(ctx context.Context, id uint, by PosCommandBy) (*models.PosAgentKey, error) {
	var row models.PosAgentKey
	if err := s.db.WithContext(ctx).Where("NOT chat").First(&row, id).Error; err != nil {
		return nil, err
	}
	err := s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		// The device first, as Create for a command does: a plan made at this
		// moment is either cancelled below or refused there.
		if err := tx.Clauses(lockForUpdate()).Where("device_id = ?", row.DeviceID).Find(&models.Device{}).Error; err != nil {
			return err
		}
		if err := tx.Clauses(lockForUpdate()).First(&row, id).Error; err != nil {
			return err
		}
		if row.RevokedAt != nil {
			return nil
		}
		now := s.commands.now()
		row.RevokedAt = &now
		if err := tx.Model(&row).Select("revoked_at").Updates(&row).Error; err != nil {
			return err
		}
		if err := s.audit(tx, "pos_agent_key.revoke", &row, by); err != nil {
			return err
		}
		var plans []models.PosCommand
		if err := tx.Clauses(lockForUpdate()).Where("agent_key_id = ? AND status = ?", id, models.PosCommandPlanned).Find(&plans).Error; err != nil {
			return err
		}
		for i := range plans {
			if err := s.commands.cancelRow(tx, &plans[i], by); err != nil {
				return err
			}
		}
		return nil
	})
	return &row, err
}

// Check returns the key behind a secret, or ErrPosKeyInvalid.
func (s *PosAgentKeyService) Check(ctx context.Context, secret string) (*models.PosAgentKey, error) {
	var row models.PosAgentKey
	err := s.db.WithContext(ctx).Where("key_hash = ? AND NOT chat", hashKey(secret)).First(&row).Error
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return nil, ErrPosKeyInvalid
	}
	if err != nil {
		return nil, err
	}
	if err := s.commands.keyWorks(s.db.WithContext(ctx), row.ID); err != nil {
		return nil, err
	}
	now := s.commands.now()
	if row.LastUsedAt == nil || now.Sub(*row.LastUsedAt) > time.Minute {
		if err := s.db.WithContext(ctx).Model(&row).UpdateColumn("last_used_at", now).Error; err != nil {
			log.Printf("[pos-agent] last use of key %d not stored: %v", row.ID, err)
		}
	}
	return &row, nil
}

// Count refuses a call when a key is used too often: an agent that runs in
// circles would fill the history and keep the tablet busy.
func (s *PosAgentKeyService) Count(ctx context.Context, k *models.PosAgentKey) error {
	n, _, err := s.limits.incrWindow(ctx, fmt.Sprintf("qd:ratelimit:pos-agent:%d", k.ID), time.Minute)
	if err != nil {
		return err
	}
	if n > posAgentPerMinute {
		return ErrPosAgentBusy
	}
	return nil
}

func (s *PosAgentKeyService) audit(tx *gorm.DB, action string, k *models.PosAgentKey, by PosCommandBy) error {
	return tx.Create(&models.AuditLog{
		AdminID: by.AdminID, AdminUsername: by.Name, Action: action, ResourceType: "pos_agent_key", ResourceID: fmt.Sprint(k.ID),
		Details: posDetails(map[string]interface{}{
			"name": k.Name, "last4": k.Last4, "admin": k.AdminName, "business_id": k.BusinessID, "device_id": k.DeviceID,
			"restaurant_id": k.RestaurantID, "pos_device_id": k.PosDeviceID, "expires_at": k.ExpiresAt,
		}),
		IP: by.IP, CreatedAt: s.commands.now(),
	}).Error
}
