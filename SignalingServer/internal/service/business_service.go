package service

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"log"
	"strings"
	"sync"
	"time"

	"quickdesk/signaling/internal/models"

	"gorm.io/gorm"
)

var (
	ErrKeyInvalid        = errors.New("key is not known")
	ErrKeyOff            = errors.New("key is turned off")
	ErrKeyNotKept        = errors.New("this key can be shown after a device connects with it")
	ErrKeyIsOn           = errors.New("turn the key off before deleting it")
	ErrLastKey           = errors.New("this is the only key of the business; make another one first")
	ErrBusinessOff       = errors.New("business is turned off")
	ErrWebAccessOff      = errors.New("web access is turned off for this business")
	ErrBusinessNotFound  = errors.New("business not found")
	ErrBusinessNameEmpty = errors.New("name is required")
	ErrBusinessNameTaken = errors.New("another business has this name")
	ErrDeviceLimitValue  = errors.New("device limit must be 1 or more")
	ErrBusinessIsHome    = errors.New("this business can't be turned off or deleted")
	ErrBusinessIsOn      = errors.New("turn the business off before deleting it")
	ErrBusinessConfirm   = errors.New("the typed name does not match")
)

const keyTouchInterval = 5 * time.Minute

// BusinessService owns businesses and their keys. Every request looks up a
// key, so both tables are kept in memory and read again after each change.
type BusinessService struct {
	db         *gorm.DB
	recordings *SessionRecordingService

	reloadMu   sync.Mutex
	mu         sync.RWMutex
	businesses map[uint]models.Business
	keys       map[string]models.BusinessKey // by hash

	touchMu sync.Mutex
	touched map[uint]time.Time
}

// NewBusinessService makes sure the home business exists and loads everything.
// legacyKey is the single key from before businesses existed (settings or .env);
// it becomes the home business's first key if that has none.
func NewBusinessService(db *gorm.DB, recordings *SessionRecordingService, legacyKey string) (*BusinessService, error) {
	s := &BusinessService{db: db, recordings: recordings, touched: map[uint]time.Time{}}
	if err := db.Exec(`INSERT INTO businesses
		(id, name, status, allow_support, web_access, remote_control, file_transfer, clipboard, ai_tools, session_recording, devices_view, created_at, updated_at)
		VALUES (1, 'DialPOS', TRUE, TRUE, FALSE, TRUE, TRUE, TRUE, TRUE, TRUE, TRUE, NOW(), NOW()) ON CONFLICT DO NOTHING`).Error; err != nil {
		return nil, err
	}
	if err := db.Exec(`SELECT setval(pg_get_serial_sequence('businesses', 'id'),
		GREATEST((SELECT MAX(id) FROM businesses), (SELECT last_value FROM businesses_id_seq)))`).Error; err != nil {
		return nil, err
	}
	var homeKeys int64
	if err := db.Model(&models.BusinessKey{}).Where("business_id = ?", models.HomeBusinessID).Count(&homeKeys).Error; err != nil {
		return nil, err
	}
	if homeKeys == 0 && legacyKey != "" {
		if err := db.Create(newBusinessKey(models.HomeBusinessID, "First key", legacyKey)).Error; err != nil {
			return nil, err
		}
		homeKeys++
	}
	if homeKeys == 0 {
		log.Println("No app key yet: apps can't connect until one is made on the Businesses page.")
	}
	return s, s.Reload()
}

// Reload reads both tables again. Until it succeeds the old values stay in use.
func (s *BusinessService) Reload() error {
	s.reloadMu.Lock()
	defer s.reloadMu.Unlock()
	var businesses []models.Business
	if err := s.db.Find(&businesses).Error; err != nil {
		return err
	}
	var keys []models.BusinessKey
	if err := s.db.Find(&keys).Error; err != nil {
		return err
	}
	byID := make(map[uint]models.Business, len(businesses))
	for _, b := range businesses {
		byID[b.ID] = b
	}
	byHash := make(map[string]models.BusinessKey, len(keys))
	for _, k := range keys {
		byHash[k.KeyHash] = k
	}
	s.mu.Lock()
	s.businesses, s.keys = byID, byHash
	s.mu.Unlock()
	return nil
}

// ByKey returns the business an app key belongs to. A key or business that is
// turned off is an error.
func (s *BusinessService) ByKey(key string) (models.Business, error) {
	if key == "" {
		return models.Business{}, ErrKeyInvalid
	}
	s.mu.RLock()
	k, known := s.keys[hashKey(key)]
	b := s.businesses[k.BusinessID]
	s.mu.RUnlock()
	switch {
	case !known || b.ID == 0:
		return models.Business{}, ErrKeyInvalid
	case !b.Status:
		return models.Business{}, ErrBusinessOff
	case !k.Status:
		return models.Business{}, ErrKeyOff
	}
	s.touchKey(k, key)
	return b, nil
}

// touchKey notes that a key was used. It also keeps the key if it was made
// before keys were stored, because only a request brings the whole key.
func (s *BusinessService) touchKey(k models.BusinessKey, key string) {
	id := k.ID
	now := time.Now().UTC()
	s.touchMu.Lock()
	fresh := now.Sub(s.touched[id]) < keyTouchInterval
	if !fresh {
		s.touched[id] = now
	}
	s.touchMu.Unlock()
	if fresh {
		return
	}
	go func() {
		if err := s.db.Model(&models.BusinessKey{}).Where("id = ?", id).Update("last_used_at", now).Error; err != nil {
			log.Printf("[Business] key last-used update failed key=%d: %v", id, err)
		}
		if k.Secret != "" {
			return
		}
		// From a struct: GORM does not encrypt a value given by column name.
		err := s.db.Model(&models.BusinessKey{}).Where("id = ?", id).Select("secret").Updates(&models.BusinessKey{Secret: key}).Error
		if err == nil {
			err = s.Reload()
		}
		if err != nil {
			log.Printf("[Business] keeping key=%d failed: %v", id, err)
		}
	}()
}

func (s *BusinessService) Get(id uint) (models.Business, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	b, ok := s.businesses[id]
	return b, ok
}

// IsOn reports whether the business exists and is turned on.
func (s *BusinessService) IsOn(id uint) bool {
	b, ok := s.Get(id)
	return ok && b.Status
}

// OnWeb returns the business of an account that uses the web page. The page
// has no key, so the business must have web access turned on.
func (s *BusinessService) OnWeb(id uint) (models.Business, error) {
	b, ok := s.Get(id)
	switch {
	case !ok:
		return models.Business{}, ErrBusinessNotFound
	case !b.Status:
		return models.Business{}, ErrBusinessOff
	case !b.WebAccess:
		return models.Business{}, ErrWebAccessOff
	}
	return b, nil
}

// CanConnect decides whether an app of business `from` may connect to a device
// of business `deviceBusinessID`: its own devices, and for the home business
// also those of businesses that allow its support. The device's business is
// returned because its feature switches apply to the session.
func (s *BusinessService) CanConnect(from models.Business, deviceBusinessID uint) (models.Business, bool) {
	target, ok := s.Get(deviceBusinessID)
	if !ok || !target.Status {
		return models.Business{}, false
	}
	return target, target.ID == from.ID || (from.ID == models.HomeBusinessID && target.AllowSupport)
}

// -----------------------------------------------------------------------
// Admin
// -----------------------------------------------------------------------

// BusinessForm is everything a superuser can set on a business.
type BusinessForm struct {
	Name         string `json:"name"`
	Status       bool   `json:"status"`
	DeviceLimit  *int   `json:"device_limit"` // null = no limit
	AllowSupport bool   `json:"allow_support"`
	WebAccess    bool   `json:"web_access"`
	models.BusinessFeatures
}

func NewBusinessForm() BusinessForm {
	return BusinessForm{Status: true, AllowSupport: true, BusinessFeatures: models.BusinessFeatures{
		RemoteControl: true, FileTransfer: true, Clipboard: true, AITools: true, SessionRecording: true, DevicesView: true,
	}}
}

// FormOf returns the current values, so a request that names only some fields
// leaves the others as they are.
func FormOf(b models.Business) BusinessForm {
	f := BusinessForm{Name: b.Name, Status: b.Status, AllowSupport: b.AllowSupport, WebAccess: b.WebAccess, BusinessFeatures: b.BusinessFeatures}
	if b.DeviceLimit != nil {
		limit := *b.DeviceLimit
		f.DeviceLimit = &limit
	}
	return f
}

func (f *BusinessForm) check(tx *gorm.DB, id uint) error {
	f.Name = cleanStationName(f.Name)
	if r := []rune(f.Name); len(r) > 100 {
		f.Name = strings.TrimSpace(string(r[:100]))
	}
	if f.Name == "" {
		return ErrBusinessNameEmpty
	}
	if f.DeviceLimit != nil && *f.DeviceLimit < 1 {
		return ErrDeviceLimitValue
	}
	if id == models.HomeBusinessID && !f.Status {
		return ErrBusinessIsHome
	}
	var same int64
	if err := tx.Model(&models.Business{}).Where("LOWER(name) = LOWER(?) AND id <> ?", f.Name, id).Count(&same).Error; err != nil {
		return err
	}
	if same > 0 {
		return ErrBusinessNameTaken
	}
	return nil
}

// Create adds a business with its first key.
func (s *BusinessService) Create(ctx context.Context, f BusinessForm) (b models.Business, key string, err error) {
	if key, err = randomBusinessKey(); err != nil {
		return b, "", err
	}
	err = s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		if err := f.check(tx, 0); err != nil {
			return err
		}
		b = models.Business{
			Name: f.Name, Status: f.Status, DeviceLimit: f.DeviceLimit,
			AllowSupport: f.AllowSupport, WebAccess: f.WebAccess, BusinessFeatures: f.BusinessFeatures,
		}
		if err := tx.Create(&b).Error; err != nil {
			return err
		}
		return tx.Create(newBusinessKey(b.ID, "First key", key)).Error
	})
	if err != nil {
		return b, "", err
	}
	return b, key, s.Reload()
}

// Update stores the form. The caller signs out and disconnects a business that
// was turned off.
func (s *BusinessService) Update(ctx context.Context, id uint, f BusinessForm) (models.Business, error) {
	var b models.Business
	err := s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		if err := lockBusiness(tx, id, &b); err != nil {
			return err
		}
		if err := f.check(tx, id); err != nil {
			return err
		}
		b.Name, b.Status, b.DeviceLimit = f.Name, f.Status, f.DeviceLimit
		b.AllowSupport, b.WebAccess, b.BusinessFeatures = f.AllowSupport, f.WebAccess, f.BusinessFeatures
		return tx.Save(&b).Error
	})
	if err != nil {
		return b, err
	}
	return b, s.Reload()
}

// Delete permanently removes a business that is turned off, with its keys,
// accounts, devices, recordings and POS commands. The audit log keeps its entries.
func (s *BusinessService) Delete(ctx context.Context, id uint, typedName string) error {
	if id == models.HomeBusinessID {
		return ErrBusinessIsHome
	}
	var recordings []models.SessionRecording
	err := s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		var b models.Business
		if err := lockBusiness(tx, id, &b); err != nil {
			return err
		}
		if b.Status {
			return ErrBusinessIsOn
		}
		if strings.TrimSpace(typedName) != b.Name {
			return ErrBusinessConfirm
		}
		users := tx.Model(&models.User{}).Select("id").Where("business_id = ?", id)
		devices := tx.Model(&models.Device{}).Select("device_id").Where("business_id = ?", id)
		if err := tx.Where("user_id IN (?) OR device_id IN (?)", users, devices).Find(&recordings).Error; err != nil {
			return err
		}
		for _, row := range []interface{}{
			&models.SessionRecording{}, &models.ConnectionHistory{}, &models.UserFavorite{}, &models.UserDevice{},
		} {
			if err := tx.Where("user_id IN (?) OR device_id IN (?)", users, devices).Delete(row).Error; err != nil {
				return err
			}
		}
		if err := tx.Where("device_id IN (?)", devices).Delete(&models.DeviceGroupMember{}).Error; err != nil {
			return err
		}
		// The keys go before the questions: a question that is just being asked holds
		// its key, and is there once the key is free.
		for _, row := range []interface{}{&models.PosCommand{}, &models.PosAgentKey{}, &models.PosChatTurn{}, &models.Device{}, &models.User{}, &models.BusinessKey{}} {
			if err := tx.Where("business_id = ?", id).Delete(row).Error; err != nil {
				return err
			}
		}
		return tx.Delete(&models.Business{}, id).Error
	})
	if err != nil {
		return err
	}
	for _, r := range recordings {
		s.recordings.removeStoredMedia(r)
	}
	return s.Reload()
}

// BusinessSummary is a business with the numbers shown in the admin list.
type BusinessSummary struct {
	models.Business
	Devices      int64      `json:"devices"`
	Accounts     int64      `json:"accounts"`
	LastActivity *time.Time `json:"last_activity"`
}

func (s *BusinessService) List(ctx context.Context) ([]BusinessSummary, error) {
	out := []BusinessSummary{}
	err := s.db.WithContext(ctx).Table("businesses b").Select(`b.*,
		(SELECT COUNT(*) FROM devices d WHERE d.business_id = b.id) AS devices,
		(SELECT COUNT(*) FROM users u WHERE u.business_id = b.id) AS accounts,
		GREATEST((SELECT MAX(d.last_seen_at) FROM devices d WHERE d.business_id = b.id),
			(SELECT MAX(k.last_used_at) FROM business_keys k WHERE k.business_id = b.id)) AS last_activity`).
		Order("b.id").Scan(&out).Error
	return out, err
}

// Members returns the accounts and devices of a business.
func (s *BusinessService) Members(ctx context.Context, id uint) (userIDs []uint, deviceIDs []string, err error) {
	if err = s.db.WithContext(ctx).Model(&models.User{}).Where("business_id = ?", id).Pluck("id", &userIDs).Error; err != nil {
		return nil, nil, err
	}
	err = s.db.WithContext(ctx).Model(&models.Device{}).Where("business_id = ?", id).Pluck("device_id", &deviceIDs).Error
	return userIDs, deviceIDs, err
}

func (s *BusinessService) Keys(ctx context.Context, businessID uint) ([]models.BusinessKey, error) {
	keys := []models.BusinessKey{}
	err := s.db.WithContext(ctx).Where("business_id = ?", businessID).Order("id").Find(&keys).Error
	for i := range keys {
		keys[i].CanShow = keys[i].Secret != ""
	}
	return keys, err
}

// RevealKey returns the whole key of a row, to show or email it again.
func (s *BusinessService) RevealKey(ctx context.Context, businessID, keyID uint) (string, error) {
	var row models.BusinessKey
	if err := s.db.WithContext(ctx).Where("id = ? AND business_id = ?", keyID, businessID).First(&row).Error; err != nil {
		return "", err
	}
	switch {
	case !row.Status:
		return "", ErrKeyOff
	case row.Secret == "":
		return "", ErrKeyNotKept
	}
	return row.Secret, nil
}

// CreateKey adds another key to a business.
func (s *BusinessService) CreateKey(ctx context.Context, businessID uint, label string) (*models.BusinessKey, string, error) {
	if _, ok := s.Get(businessID); !ok {
		return nil, "", ErrBusinessNotFound
	}
	key, err := randomBusinessKey()
	if err != nil {
		return nil, "", err
	}
	row := newBusinessKey(businessID, cleanKeyLabel(label), key)
	if err := s.db.WithContext(ctx).Create(row).Error; err != nil {
		return nil, "", err
	}
	return row, key, s.Reload()
}

// KeyRow returns the stored row of a working key that belongs to the business.
// Unlike ByKey it does not count as the key being used.
func (s *BusinessService) KeyRow(businessID uint, key string) (models.BusinessKey, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	k, known := s.keys[hashKey(key)]
	switch {
	case !known || k.BusinessID != businessID:
		return models.BusinessKey{}, ErrKeyInvalid
	case !k.Status:
		return models.BusinessKey{}, ErrKeyOff
	}
	return k, nil
}

// UpdateKey changes a key's label or turns it on or off; nil leaves a value.
func (s *BusinessService) UpdateKey(ctx context.Context, businessID, keyID uint, label *string, status *bool) (*models.BusinessKey, error) {
	var row models.BusinessKey
	if err := s.db.WithContext(ctx).Where("id = ? AND business_id = ?", keyID, businessID).First(&row).Error; err != nil {
		return nil, err
	}
	updates := map[string]interface{}{}
	if label != nil {
		row.Label = cleanKeyLabel(*label)
		updates["label"] = row.Label
	}
	if status != nil {
		row.Status = *status
		updates["status"] = row.Status
	}
	if len(updates) > 0 {
		if err := s.db.WithContext(ctx).Model(&models.BusinessKey{}).Where("id = ?", row.ID).Updates(updates).Error; err != nil {
			return nil, err
		}
	}
	return &row, s.Reload()
}

// DeleteKey permanently removes a key that is turned off. A business keeps at
// least one: a home business without any would get its first key back, turned
// on, at the next start.
func (s *BusinessService) DeleteKey(ctx context.Context, businessID, keyID uint) (models.BusinessKey, error) {
	var row models.BusinessKey
	err := s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		var b models.Business
		if err := lockBusiness(tx, businessID, &b); err != nil {
			return err
		}
		if err := tx.Where("id = ? AND business_id = ?", keyID, businessID).First(&row).Error; err != nil {
			return err
		}
		if row.Status {
			return ErrKeyIsOn
		}
		var all int64
		if err := tx.Model(&models.BusinessKey{}).Where("business_id = ?", businessID).Count(&all).Error; err != nil {
			return err
		}
		if all < 2 {
			return ErrLastKey
		}
		// Still off: someone may have turned it on since it was read.
		res := tx.Where("status = FALSE").Delete(&models.BusinessKey{}, row.ID)
		if res.Error == nil && res.RowsAffected == 0 {
			return ErrKeyIsOn
		}
		return res.Error
	})
	if err != nil {
		return row, err
	}
	return row, s.Reload()
}

// -----------------------------------------------------------------------
// helpers
// -----------------------------------------------------------------------

// lockBusiness loads a business and keeps it locked until the transaction ends.
func lockBusiness(tx *gorm.DB, id uint, b *models.Business) error {
	err := tx.Clauses(lockForUpdate()).First(b, id).Error
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return ErrBusinessNotFound
	}
	return err
}

func hashKey(key string) string {
	sum := sha256.Sum256([]byte(key))
	return hex.EncodeToString(sum[:])
}

func newBusinessKey(businessID uint, label, key string) *models.BusinessKey {
	row := &models.BusinessKey{BusinessID: businessID, Label: label, KeyHash: hashKey(key), Secret: key, CanShow: true, Status: true}
	if len(key) >= 16 {
		row.Last4 = key[len(key)-4:]
	}
	return row
}

func randomBusinessKey() (string, error) {
	b := make([]byte, 24)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return "dsk_" + hex.EncodeToString(b), nil
}

func cleanKeyLabel(label string) string {
	label = cleanStationName(label)
	if r := []rune(label); len(r) > 100 {
		label = strings.TrimSpace(string(r[:100]))
	}
	if label == "" {
		label = "Key"
	}
	return label
}
