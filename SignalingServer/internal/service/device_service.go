package service

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/binary"
	"errors"
	"fmt"
	"log"
	"strings"
	"time"
	"unicode/utf8"
	"unicode"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"

	"github.com/google/uuid"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

// DeviceService owns the device lifecycle under the v1 API:
//   - Provision (搂2.5): allocate (device_id, device_secret) on first run
//     or rotate on machine_fingerprint mismatch.
//   - Heartbeat / last-seen bookkeeping.
//   - Access-code storage + verify.
//   - Secret verification (for device_secret Bearer middleware).
//
// All presence state (online/wsconn) lives in PresenceService; DeviceService
// only touches PostgreSQL.
type DeviceService struct {
	repo    *repository.DeviceRepository
	secrets *DeviceSecretService
}

// One minute keeps last_seen_at useful as "last seen" for an offline device.
const heartbeatDBUpdateInterval = time.Minute

const maxStationNameLen = 128

func NewDeviceService(repo *repository.DeviceRepository, secrets *DeviceSecretService) *DeviceService {
	return &DeviceService{repo: repo, secrets: secrets}
}

// ProvisionRequest is the decoded body of POST /v1/devices:provision.
type ProvisionRequest struct {
	BusinessID         uint   `json:"-"` // from the API key
	DeviceUUID         string `json:"device_uuid"`
	MachineFingerprint string `json:"machine_fingerprint,omitempty"`
	OS                 string `json:"os,omitempty"`
	OSVersion          string `json:"os_version,omitempty"`
	AppVersion         string `json:"app_version,omitempty"`
}

// ProvisionResult is what we return to the host. The DeviceSecret is the
// plaintext; callers MUST treat it as sensitive and return it to the host
// exactly once.
type ProvisionResult struct {
	DeviceID     string
	DeviceSecret string
	IsNew        bool
}

// Provision allocates or rotates a device_secret for the given device_uuid.
//   - New UUID 鈫?create device + allocate device_id + secret.
//   - Existing UUID 鈫?keep device_id, user_id, access_code, etc. intact, but
//     rotate device_secret (old secret is invalidated).
func (s *DeviceService) Provision(ctx context.Context, req ProvisionRequest) (ProvisionResult, error) {
	if req.DeviceUUID == "" {
		return ProvisionResult{}, errors.New("device_uuid is required")
	}
	if req.BusinessID == 0 {
		return ProvisionResult{}, ErrBusinessNotFound // never fall back to the column default
	}

	// 1. Generate a fresh plaintext secret + hash.
	plaintext, err := s.secrets.Generate()
	if err != nil {
		return ProvisionResult{}, fmt.Errorf("gen secret: %w", err)
	}
	hash, err := s.secrets.Hash(plaintext)
	if err != nil {
		return ProvisionResult{}, fmt.Errorf("hash secret: %w", err)
	}

	// 2. Existing UUID?
	// Locked, so it can't undo a move to another business that runs now.
	var existing models.Device
	err = s.repo.DB(ctx).Transaction(func(tx *gorm.DB) error {
		if err := tx.Clauses(lockForUpdate()).Where("device_uuid = ?", req.DeviceUUID).First(&existing).Error; err != nil {
			return err
		}
		if existing.BusinessID != req.BusinessID {
			return ErrDeviceOtherBusiness
		}
		existing.DeviceSecretHash = hash
		if req.OS != "" {
			existing.OS = req.OS
		}
		if req.OSVersion != "" {
			existing.OSVersion = req.OSVersion
		}
		if req.AppVersion != "" {
			existing.AppVersion = req.AppVersion
		}
		if req.MachineFingerprint != "" {
			existing.MachineFingerprint = req.MachineFingerprint
		}
		existing.LastSeenAt = time.Now().UTC()
		return tx.Save(&existing).Error
	})
	if err == nil {
		log.Printf("[Device] Provision rotated secret for device_id=%s uuid=%s", existing.DeviceID, existing.DeviceUUID)
		return ProvisionResult{DeviceID: existing.DeviceID, DeviceSecret: plaintext, IsNew: false}, nil
	}
	if !errors.Is(err, gorm.ErrRecordNotFound) {
		return ProvisionResult{}, fmt.Errorf("existing device: %w", err)
	}

	// 3. Brand new UUID 鈫?allocate fresh device_id.
	deviceID, err := s.allocateDeviceID(ctx)
	if err != nil {
		return ProvisionResult{}, err
	}

	device := &models.Device{
		BusinessID:         req.BusinessID,
		DeviceID:           deviceID,
		DeviceUUID:         req.DeviceUUID,
		DeviceSecretHash:   hash,
		MachineFingerprint: req.MachineFingerprint,
		OS:                 req.OS,
		OSVersion:          req.OSVersion,
		AppVersion:         req.AppVersion,
		LastSeenAt:         time.Now().UTC(),
	}
	if err := s.repo.DB(ctx).Transaction(func(tx *gorm.DB) error {
		if err := checkDeviceLimit(tx, req.BusinessID); err != nil {
			return err
		}
		return tx.Create(device).Error
	}); err != nil {
		return ProvisionResult{}, fmt.Errorf("create device: %w", err)
	}
	log.Printf("[Device] Provisioned new device: device_id=%s uuid=%s", deviceID, req.DeviceUUID)
	return ProvisionResult{DeviceID: deviceID, DeviceSecret: plaintext, IsNew: true}, nil
}

var (
	ErrDeviceOtherBusiness = errors.New("this device belongs to another business")
	ErrDeviceLimitReached  = errors.New("this business has reached its device limit")
)

// checkDeviceLimit fails when the business has no room for one more device. It
// locks the business, so two devices can't both take the last place.
func checkDeviceLimit(tx *gorm.DB, businessID uint) error {
	var b models.Business
	if err := lockBusiness(tx, businessID, &b); err != nil {
		return err
	}
	if b.DeviceLimit == nil {
		return nil
	}
	var used int64
	if err := tx.Model(&models.Device{}).Where("business_id = ?", businessID).Count(&used).Error; err != nil {
		return err
	}
	if used >= int64(*b.DeviceLimit) {
		return ErrDeviceLimitReached
	}
	return nil
}

// MoveToBusiness gives a device to another business. The old business keeps
// nothing: the owner is unbound, and its accounts lose their names and
// favorites for the device. The device works again once it uses a key of the new
// business.
func (s *DeviceService) MoveToBusiness(ctx context.Context, deviceID string, businessID uint) (previousOwner *uint, moved bool, err error) {
	err = s.repo.DB(ctx).Transaction(func(tx *gorm.DB) error {
		var d models.Device
		if err := tx.Clauses(lockForUpdate()).Where("device_id = ?", deviceID).First(&d).Error; err != nil {
			return err
		}
		if d.BusinessID == businessID {
			return nil
		}
		if err := checkDeviceLimit(tx, businessID); err != nil {
			return err
		}
		previousOwner, moved = d.UserID, true
		for _, row := range []interface{}{&models.UserDevice{}, &models.UserFavorite{}} {
			if err := tx.Where("device_id = ?", deviceID).Delete(row).Error; err != nil {
				return err
			}
		}
		return tx.Model(&models.Device{}).Where("device_id = ?", deviceID).
			Updates(map[string]interface{}{"business_id": businessID, "user_id": nil, "logged_in": false}).Error
	})
	return previousOwner, moved, err
}

// VerifyDeviceSecret is used by the Bearer-device-secret middleware. The device
// is returned so the middleware can compare its business.
func (s *DeviceService) VerifyDeviceSecret(ctx context.Context, deviceID, plaintext string) (*models.Device, bool, error) {
	d, err := s.repo.GetByDeviceID(ctx, deviceID)
	if err != nil {
		return nil, false, err
	}
	if d.DeviceSecretHash == "" {
		return d, false, nil
	}
	ok, err := s.secrets.Verify(plaintext, d.DeviceSecretHash)
	if ok && needsDeviceSecretRehash(d.DeviceSecretHash) {
		if hash, hErr := s.secrets.Hash(plaintext); hErr == nil {
			_ = s.repo.SetDeviceSecretHash(ctx, deviceID, hash)
		}
	}
	return d, ok, err
}

func needsDeviceSecretRehash(stored string) bool {
	parts := strings.Split(stored, "$")
	if len(parts) != 7 || parts[0] != "argon2id" {
		return false
	}
	return parts[2] != "t=1" || parts[3] != "m=8192" || parts[4] != "p=1"
}

// RotateSecret generates a new plaintext secret (used by admin
// `POST /v1/admin/devices/:id/secret:rotate`). Returns the plaintext once.
func (s *DeviceService) RotateSecret(ctx context.Context, deviceID string) (string, error) {
	plaintext, err := s.secrets.Generate()
	if err != nil {
		return "", err
	}
	hash, err := s.secrets.Hash(plaintext)
	if err != nil {
		return "", err
	}
	if err := s.repo.SetDeviceSecretHash(ctx, deviceID, hash); err != nil {
		return "", err
	}
	return plaintext, nil
}

// Heartbeat refreshes coarse DB bookkeeping at a low frequency. Presence key
// refresh is the caller's responsibility (PresenceService), and is the
// authoritative online signal. Keeping DB writes off the hot path avoids a
// write storm when many hosts heartbeat every few seconds.
func (s *DeviceService) Heartbeat(ctx context.Context, deviceID, os, osVersion, appVersion string) error {
	return s.repo.UpdateHeartbeatIfStale(ctx, deviceID, os, osVersion, appVersion, time.Now().UTC().Add(-heartbeatDBUpdateInterval))
}

// UpdateStationInfo stores the restaurant / station name reported by the
// device and returns the device when a name changed (nil when nothing did).
func (s *DeviceService) UpdateStationInfo(ctx context.Context, deviceID, restaurant, station string) (*models.Device, error) {
	changed, err := s.repo.UpdateStationInfo(ctx, deviceID, cleanStationName(restaurant), cleanStationName(station))
	if err != nil || !changed {
		return nil, err
	}
	return s.repo.GetByDeviceID(ctx, deviceID)
}

// SetFollowsFeatures remembers that the device's app obeys the feature
// switches of its business.
func (s *DeviceService) SetFollowsFeatures(ctx context.Context, deviceID string) error {
	return s.repo.SetFollowsFeatures(ctx, deviceID)
}

// UpdatePos stores where the device's POS commands go. An id that is missing or
// too long is not one a command could be sent to, so nothing is stored.
func (s *DeviceService) UpdatePos(ctx context.Context, deviceID, restaurantID, posDeviceID string, remoteCommands bool) error {
	for _, id := range []string{restaurantID, posDeviceID} {
		if id == "" || len(id) > 128 || strings.ContainsRune(id, 0) || !utf8.ValidString(id) {
			return nil
		}
	}
	return s.repo.UpdatePos(ctx, deviceID, restaurantID, posDeviceID, remoteCommands)
}

// Registrations returns the account's own records (remark, edited names) for
// the given devices, keyed by device_id. Missing devices are simply absent.
func (s *DeviceService) Registrations(ctx context.Context, userID uint, deviceIDs ...string) map[string]models.UserDevice {
	return registrations(s.repo.DB(ctx), userID, deviceIDs)
}

// OwnerRegistrations returns each device's registration with the account that
// owns it, keyed by device_id, for views across accounts.
func (s *DeviceService) OwnerRegistrations(ctx context.Context, deviceIDs ...string) map[string]models.UserDevice {
	out := make(map[string]models.UserDevice, len(deviceIDs))
	if len(deviceIDs) == 0 {
		return out
	}
	var rows []models.UserDevice
	err := s.repo.DB(ctx).
		Joins("JOIN devices ON devices.device_id = user_devices.device_id AND devices.user_id = user_devices.user_id").
		Where("user_devices.device_id IN ?", deviceIDs).
		Find(&rows).Error
	if err != nil {
		log.Printf("[Device] owner registrations lookup failed: %v", err)
	}
	for _, r := range rows {
		out[r.DeviceID] = r
	}
	return out
}

func registrations(db *gorm.DB, userID uint, deviceIDs []string) map[string]models.UserDevice {
	out := make(map[string]models.UserDevice, len(deviceIDs))
	if len(deviceIDs) == 0 {
		return out
	}
	var rows []models.UserDevice
	if err := db.Where("user_id = ? AND device_id IN ?", userID, deviceIDs).Find(&rows).Error; err != nil {
		log.Printf("[Device] registrations lookup failed user=%d: %v", userID, err)
	}
	for _, r := range rows {
		out[r.DeviceID] = r
	}
	return out
}

// DisplayNames is what an account sees: the names it typed, and where it typed
// none, the names the device reports.
func DisplayNames(d *models.Device, own models.UserDevice) (restaurant, station string) {
	restaurant, station = own.RestaurantName, own.StationName
	if restaurant == "" {
		restaurant = d.RestaurantName
	}
	if station == "" {
		station = d.StationName
	}
	return restaurant, station
}

// RenameInput carries the names to change; nil leaves a name as it is and an
// empty one goes back to the name the device reports.
type RenameInput struct {
	RestaurantName *string
	StationName    *string
}

// Rename stores the account's own names for a device it has registered, or one
// that is in its favorites. It returns the names the account now sees and
// whether the device is registered to the account.
func (s *DeviceService) Rename(ctx context.Context, deviceID string, userID uint, in RenameInput) (restaurant, station string, registered bool, err error) {
	err = s.repo.DB(ctx).Transaction(func(tx *gorm.DB) error {
		var d models.Device
		if err := tx.Where("device_id = ?", deviceID).First(&d).Error; err != nil && !errors.Is(err, gorm.ErrRecordNotFound) {
			return err
		}
		registered = d.UserID != nil && *d.UserID == userID
		if !registered {
			var favorites int64
			if err := tx.Model(&models.UserFavorite{}).
				Where("user_id = ? AND device_id = ?", userID, deviceID).Count(&favorites).Error; err != nil {
				return err
			}
			if favorites == 0 {
				return ErrDeviceNotOwned
			}
			var supported int64
			if err := supportedDevices(tx.Model(&models.Device{})).
				Where("device_id = ? AND ? IN (SELECT id FROM users WHERE business_id = ?)", deviceID, userID, models.HomeBusinessID).
				Count(&supported).Error; err != nil {
				return err
			}
			if supported == 0 {
				d = models.Device{} // never show someone else's device names
			}
		}

		own := registrations(tx, userID, []string{deviceID})[deviceID]
		apply := func(stored *string, name *string, reported string) {
			if name == nil {
				return
			}
			*stored = cleanStationName(*name)
			if *stored == reported {
				*stored = "" // same as the device says: keep following the device
			}
		}
		apply(&own.RestaurantName, in.RestaurantName, d.RestaurantName)
		apply(&own.StationName, in.StationName, d.StationName)

		if err := saveOwnNames(tx, userID, deviceID, registered, own); err != nil {
			return err
		}
		restaurant, station = DisplayNames(&d, own)
		return nil
	})
	return restaurant, station, registered, err
}

// saveOwnNames stores the names an account uses for a device.
func saveOwnNames(tx *gorm.DB, userID uint, deviceID string, registered bool, own models.UserDevice) error {
	// A map, not the struct: GORM would replace status=false by its default.
	now := time.Now().UTC()
	return tx.Model(&models.UserDevice{}).Clauses(clause.OnConflict{
		Columns:   []clause.Column{{Name: "user_id"}, {Name: "device_id"}},
		DoUpdates: clause.AssignmentColumns([]string{"restaurant_name", "station_name", "updated_at"}),
	}).Create(map[string]interface{}{
		"user_id": userID, "device_id": deviceID, "status": registered,
		"restaurant_name": own.RestaurantName, "station_name": own.StationName,
		"first_bound_at": now, "created_at": now, "updated_at": now,
	}).Error
}

// cleanStationName makes a name safe for a one-line list: control
// characters and repeated spaces collapse to one space, length is capped.
func cleanStationName(name string) string {
	name = strings.Join(strings.FieldsFunc(strings.ToValidUTF8(name, ""), func(r rune) bool {
		return unicode.IsSpace(r) || unicode.IsControl(r)
	}), " ")
	if r := []rune(name); len(r) > maxStationNameLen {
		name = strings.TrimSpace(string(r[:maxStationNameLen]))
	}
	return name
}

// SetAccessCode stores the access_code (encrypted at rest). Called from
// PUT /v1/devices/:id/access-code (host-reported, Qt-uploaded).
func (s *DeviceService) SetAccessCode(ctx context.Context, deviceID, code string) error {
	return s.repo.SetAccessCode(ctx, deviceID, code)
}

// VerifyAccessCode does a constant-time comparison against the stored
// code. Used by POST /v1/devices/:id/access-code:verify
// (and only there — host signaling auth goes through signal_token).
func (s *DeviceService) VerifyAccessCode(ctx context.Context, deviceID, code string) (deviceExists, matches bool, err error) {
	d, err := s.repo.GetByDeviceID(ctx, deviceID)
	if err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return false, false, nil
		}
		return false, false, err
	}
	if d.AccessCode == "" {
		return true, false, nil
	}
	// Constant-time compare (§2.16). subtle.ConstantTimeCompare already
	// handles the equal-length case safely (returns 0 for unequal lengths
	// without leaking timing).
	match := subtle.ConstantTimeCompare([]byte(d.AccessCode), []byte(code)) == 1
	return true, match, nil
}

// BindResult tells the caller what actually happened during BindToUser so
// it can publish the right event (device.bound vs. device.ownership.lost+
// device.added for a takeover).
type BindResult struct {
	Device        *models.Device
	PreviousOwner *uint // nil if the device was unbound before; non-nil on takeover
	AlreadyOwned  bool  // true if the caller already owned the device (idempotent POST)
}

// BindToUser implements POST /v1/me/devices: the current user claims the
// device, optionally taking it over from another owner.
//
// The whole flip happens inside a SERIALIZABLE-ish transaction with
// SELECT ... FOR UPDATE on the device row so two users racing to bind the
// same device see strict ordering (搂2.14).
//
// A device of another business looks like one that doesn't exist.
func (s *DeviceService) BindToUser(ctx context.Context, businessID uint, deviceID string, userID uint, accessCode string, keepOwner bool) (BindResult, error) {
	var out BindResult
	err := s.repo.DB(ctx).Transaction(func(tx *gorm.DB) error {
		var d models.Device
		if err := tx.Clauses(lockForUpdate()).Where("device_id = ? AND business_id = ?", deviceID, businessID).First(&d).Error; err != nil {
			return err
		}
		if err := CheckBindProof(&d, userID, accessCode); err != nil {
			return err
		}

		// Idempotent: same user re-binding.
		if d.UserID != nil && *d.UserID == userID {
			d.LoggedIn = true
			if err := tx.Save(&d).Error; err != nil {
				return err
			}
			// Keep the user_devices row fresh (status=true).
			s.upsertUserDevice(tx, userID, deviceID)
			out = BindResult{Device: &d, AlreadyOwned: true}
			return nil
		}

		if keepOwner && d.UserID != nil {
			return ErrBindHasOwner
		}

		// Takeover: remember the previous owner so the handler can notify.
		var prev *uint
		if d.UserID != nil {
			prevCopy := *d.UserID
			prev = &prevCopy
			// Mark the previous owner's binding inactive.
			if err := tx.Model(&models.UserDevice{}).
				Where("user_id = ? AND device_id = ?", *d.UserID, deviceID).
				Update("status", false).Error; err != nil {
				return err
			}
		}

		d.UserID = &userID
		d.LoggedIn = true
		if err := tx.Save(&d).Error; err != nil {
			return err
		}
		s.upsertUserDevice(tx, userID, deviceID)
		out = BindResult{Device: &d, PreviousOwner: prev}
		return nil
	})
	return out, err
}

// ErrBindProofRequired / ErrBindProofInvalid: a bind that is not the current
// owner re-binding must carry the device's current access code.
var (
	ErrBindProofRequired = errors.New("access_code is required to bind this device")
	ErrBindProofInvalid  = errors.New("access_code does not match this device")
	// ErrBindHasOwner: the caller asked not to take the device over.
	ErrBindHasOwner = errors.New("this device belongs to another account")
)

// CheckBindProof decides whether userID may bind d. Owning a device exposes
// its access code and code-free control, so a bound-by-ID-alone claim (or
// takeover) would hand any account any device. Only the current owner may
// re-bind without proof; everyone else must present the device's current
// access code, compared in constant time.
func CheckBindProof(d *models.Device, userID uint, accessCode string) error {
	if d.UserID != nil && *d.UserID == userID {
		return nil
	}
	if accessCode == "" {
		return ErrBindProofRequired
	}
	if d.AccessCode == "" || subtle.ConstantTimeCompare([]byte(d.AccessCode), []byte(accessCode)) != 1 {
		return ErrBindProofInvalid
	}
	return nil
}

// upsertUserDevice creates or reactivates a (user_id, device_id) binding.
func (s *DeviceService) upsertUserDevice(tx *gorm.DB, userID uint, deviceID string) {
	var ud models.UserDevice
	err := tx.Where("user_id = ? AND device_id = ?", userID, deviceID).First(&ud).Error
	now := time.Now().UTC()
	if errors.Is(err, gorm.ErrRecordNotFound) {
		tx.Create(&models.UserDevice{
			UserID:       userID,
			DeviceID:     deviceID,
			Status:       true,
			FirstBoundAt: now,
		})
		return
	}
	if err != nil {
		return
	}
	ud.Status = true
	tx.Save(&ud)
}

// UnbindFromUser implements DELETE /v1/me/devices/:id: clears user_id +
// logged_in on the device, flips the user_device row to inactive (dropping the
// names the account typed) and removes the account's favorite for it. The
// connection history stays. Nothing brings the device back by itself: binding
// again needs its access code (CheckBindProof).
func (s *DeviceService) UnbindFromUser(ctx context.Context, deviceID string, userID uint) (favoriteRemoved bool, err error) {
	err = s.repo.DB(ctx).Transaction(func(tx *gorm.DB) error {
		var d models.Device
		if err := tx.Clauses(lockForUpdate()).Where("device_id = ?", deviceID).First(&d).Error; err != nil {
			return err
		}
		owned := d.UserID != nil && *d.UserID == userID
		if owned {
			d.UserID = nil
			d.LoggedIn = false
			if err := tx.Save(&d).Error; err != nil {
				return err
			}
		}
		fav := tx.Where("user_id = ? AND device_id = ?", userID, deviceID).Delete(&models.UserFavorite{})
		if fav.Error != nil {
			return fav.Error
		}
		favoriteRemoved = fav.RowsAffected > 0
		if !owned && !favoriteRemoved {
			return ErrDeviceNotOwned
		}
		return tx.Model(&models.UserDevice{}).
			Where("user_id = ? AND device_id = ?", userID, deviceID).
			Updates(map[string]interface{}{"status": false, "restaurant_name": "", "station_name": ""}).Error
	})
	return favoriteRemoved, err
}

// ClearSession implements DELETE /v1/me/devices/:id/session 鈥?flips
// logged_in=false while leaving ownership intact. Qt calls this as
// step 1 of the logout flow (搂2.11).
func (s *DeviceService) ClearSession(ctx context.Context, deviceID string, userID uint) error {
	return s.repo.DB(ctx).Transaction(func(tx *gorm.DB) error {
		var d models.Device
		if err := tx.Clauses(lockForUpdate()).Where("device_id = ?", deviceID).First(&d).Error; err != nil {
			return err
		}
		if d.UserID == nil || *d.UserID != userID {
			return ErrDeviceNotOwned
		}
		d.LoggedIn = false
		return tx.Save(&d).Error
	})
}

// PatchMeta partially updates device metadata the owner controls.
type PatchMetaInput struct {
	DeviceName *string
	Remark     *string // goes on user_devices, not devices
}

// PatchMeta updates device_name on devices and/or remark on user_devices.
// The caller must be the current owner; we enforce that inside the tx.
func (s *DeviceService) PatchMeta(ctx context.Context, deviceID string, userID uint, in PatchMetaInput) error {
	return s.repo.DB(ctx).Transaction(func(tx *gorm.DB) error {
		var d models.Device
		if err := tx.Where("device_id = ?", deviceID).First(&d).Error; err != nil {
			return err
		}
		if d.UserID == nil || *d.UserID != userID {
			return ErrDeviceNotOwned
		}
		if in.DeviceName != nil {
			if err := tx.Model(&models.Device{}).
				Where("device_id = ?", deviceID).
				Update("device_name", *in.DeviceName).Error; err != nil {
				return err
			}
		}
		if in.Remark != nil {
			s.upsertUserDevice(tx, userID, deviceID)
			if err := tx.Model(&models.UserDevice{}).
				Where("user_id = ? AND device_id = ?", userID, deviceID).
				Update("remark", *in.Remark).Error; err != nil {
				return err
			}
		}
		return nil
	})
}

// ErrDeviceNotOwned is returned when a per-user endpoint is invoked with a
// device_id that doesn't belong to the caller.
var ErrDeviceNotOwned = errors.New("device not owned by caller")

// AdminForceUnbind clears user_id + logged_in, used by
// POST /v1/admin/devices/:id/unbind.
func (s *DeviceService) AdminForceUnbind(ctx context.Context, deviceID string) (*uint, error) {
	var previousOwner *uint
	err := s.repo.DB(ctx).Transaction(func(tx *gorm.DB) error {
		var d models.Device
		if err := tx.Clauses(lockForUpdate()).Where("device_id = ?", deviceID).First(&d).Error; err != nil {
			return err
		}
		if d.UserID != nil {
			prev := *d.UserID
			previousOwner = &prev
			if err := tx.Model(&models.UserDevice{}).
				Where("user_id = ? AND device_id = ?", prev, deviceID).
				Update("status", false).Error; err != nil {
				return err
			}
		}
		d.UserID = nil
		d.LoggedIn = false
		return tx.Save(&d).Error
	})
	return previousOwner, err
}

func (s *DeviceService) GetByDeviceID(ctx context.Context, deviceID string) (*models.Device, error) {
	return s.repo.GetByDeviceID(ctx, deviceID)
}

func (s *DeviceService) GetByDeviceIDWithUser(ctx context.Context, deviceID string) (*models.Device, error) {
	return s.repo.GetByDeviceIDWithUser(ctx, deviceID)
}

func (s *DeviceService) ListByUser(ctx context.Context, userID uint) ([]models.Device, error) {
	return s.repo.ListByUser(ctx, userID)
}

// DeviceAdminListParams is re-exported from the repository so handlers
// don't have to import the repository package directly.
type DeviceAdminListParams = repository.AdminListParams

func (s *DeviceService) ListAdmin(ctx context.Context, p DeviceAdminListParams) ([]models.Device, int64, error) {
	return s.repo.ListAdmin(ctx, p)
}

func (s *DeviceService) AllDeviceIDs(ctx context.Context) ([]string, error) {
	return s.repo.AllDeviceIDs(ctx)
}

func (s *DeviceService) CountSince(ctx context.Context, since time.Time) (int64, error) {
	return s.repo.CountSince(ctx, since)
}

func (s *DeviceService) Delete(ctx context.Context, deviceID string) error {
	return s.repo.Delete(ctx, deviceID)
}

// allocateDeviceID tries up to 10 cryptographically-random 9-digit IDs,
// falling back to UUID-derived uniqueness if collisions persist. A real
// collision at this sample space is essentially impossible but the retry
// loop is cheap insurance against a hot key.
func (s *DeviceService) allocateDeviceID(ctx context.Context) (string, error) {
	for i := 0; i < 10; i++ {
		id := randomNineDigit()
		_, err := s.repo.GetByDeviceID(ctx, id)
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return id, nil
		}
		if err != nil {
			return "", fmt.Errorf("check device_id: %w", err)
		}
	}
	// Fallback using a UUID-derived numeric suffix.
	u := uuid.New()
	n := binary.BigEndian.Uint32(u[:4])
	fallback := fmt.Sprintf("%09d", n%1_000_000_000)
	if _, err := s.repo.GetByDeviceID(ctx, fallback); errors.Is(err, gorm.ErrRecordNotFound) {
		return fallback, nil
	}
	return "", errors.New("exhausted device_id allocation retries")
}

func randomNineDigit() string {
	var buf [4]byte
	_, _ = rand.Read(buf[:])
	n := binary.BigEndian.Uint32(buf[:])
	// 100_000_000 .. 999_999_999
	return fmt.Sprintf("%09d", 100_000_000+n%900_000_000)
}
