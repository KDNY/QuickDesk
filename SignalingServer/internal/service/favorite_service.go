package service

import (
	"context"
	"errors"
	"time"

	"quickdesk/signaling/internal/models"

	"gorm.io/gorm"
)

// FavoriteService implements the user-scoped /v1/me/favorites surface.
// Favorites are per-user bookmarks of remote devices, with an optional
// access_password cached so the user can connect without retyping it.
type FavoriteService struct {
	db *gorm.DB
}

func NewFavoriteService(db *gorm.DB) *FavoriteService {
	return &FavoriteService{db: db}
}

var (
	ErrFavoriteNotFound = errors.New("favorite not found")
	ErrFavoriteExists   = errors.New("favorite already exists for this device")
)

// FavoriteItem is a favorite plus the names this account typed for the device.
// Names reported by a device the account does not own are never included.
type FavoriteItem struct {
	models.UserFavorite
	RestaurantName string `json:"restaurant_name"`
	StationName    string `json:"station_name"`
}

func (s *FavoriteService) List(ctx context.Context, userID uint) ([]FavoriteItem, error) {
	var favorites []models.UserFavorite
	if err := s.db.WithContext(ctx).
		Where("user_id = ?", userID).
		Order("updated_at DESC").
		Find(&favorites).Error; err != nil {
		return nil, err
	}
	ids := make([]string, 0, len(favorites))
	for _, f := range favorites {
		ids = append(ids, f.DeviceID)
	}
	own := registrations(s.db.WithContext(ctx), userID, ids)

	// A device saved for support comes with its current code, like the devices
	// the account owns (see SaveForSupport).
	supported, err := s.SupportedDevices(ctx, userID)
	if err != nil {
		return nil, err
	}
	codes := make(map[string]string, len(supported))
	for _, d := range supported {
		codes[d.DeviceID] = d.AccessCode
	}

	out := make([]FavoriteItem, 0, len(favorites))
	for _, f := range favorites {
		if code := codes[f.DeviceID]; code != "" {
			f.AccessPassword = code
		}
		out = append(out, FavoriteItem{f, own[f.DeviceID].RestaurantName, own[f.DeviceID].StationName})
	}
	return out, nil
}

type FavoriteInput struct {
	DeviceID       string
	DeviceName     string
	AccessPassword string
}

// supportedDevices are the devices of customers that allow our support.
func supportedDevices(db *gorm.DB) *gorm.DB {
	return db.Where("business_id IN (SELECT id FROM businesses WHERE id <> ? AND status AND allow_support)", models.HomeBusinessID)
}

// SupportedDevices are the customers' devices userID saved for support. They
// belong in its client list next to the devices it owns. LoggedIn is about the
// customer's account, and apps ask for the code when it is false; support has
// the current code already, so it is always set here.
func (s *FavoriteService) SupportedDevices(ctx context.Context, userID uint) ([]models.Device, error) {
	var devices []models.Device
	err := supportedDevices(s.db.WithContext(ctx)).
		Where("device_id IN (SELECT device_id FROM user_favorites WHERE user_id = ?)", userID).
		Where("? IN (SELECT id FROM users WHERE business_id = ?)", userID, models.HomeBusinessID).
		Order("id").Find(&devices).Error
	for i := range devices {
		devices[i].LoggedIn = true
	}
	return devices, err
}

// SaveForSupport puts a customer's device in the favorites of an account of the
// home business; the customer stays the owner. It takes the device's current
// access code as proof, once: it is the only way such a device gets into the
// favorites, so List can hand out the current code afterwards. Fails with
// gorm.ErrRecordNotFound for everyone and everything else.
func (s *FavoriteService) SaveForSupport(ctx context.Context, businessID, userID uint, deviceID, accessCode string) (*FavoriteItem, error) {
	if businessID != models.HomeBusinessID {
		return nil, gorm.ErrRecordNotFound
	}
	var out FavoriteItem
	err := s.db.WithContext(ctx).Transaction(func(tx *gorm.DB) error {
		var d models.Device
		if err := supportedDevices(tx).Clauses(lockForUpdate()).Where("device_id = ?", deviceID).First(&d).Error; err != nil {
			return err
		}
		if err := CheckBindProof(&d, userID, accessCode); err != nil {
			return err
		}
		now := time.Now().UTC()
		fav := models.UserFavorite{UserID: userID, DeviceID: deviceID, DeviceName: d.DeviceName, CreatedAt: now, UpdatedAt: now}
		// The device row is locked, so nobody else saves it meanwhile. No ON
		// CONFLICT: databases made by AutoMigrate never got the unique index.
		if err := tx.Where("user_id = ? AND device_id = ?", userID, deviceID).FirstOrCreate(&fav).Error; err != nil {
			return err
		}

		// Start with the names the device reports; names already typed stay.
		own := registrations(tx, userID, []string{deviceID})[deviceID]
		own.RestaurantName, own.StationName = DisplayNames(&d, own)
		if own.RestaurantName == "" {
			if err := tx.Model(&models.Business{}).Select("name").Where("id = ?", d.BusinessID).Scan(&own.RestaurantName).Error; err != nil {
				return err
			}
		}
		fav.AccessPassword = d.AccessCode
		out = FavoriteItem{fav, own.RestaurantName, own.StationName}
		return saveOwnNames(tx, userID, deviceID, false, own)
	})
	if err != nil {
		return nil, err
	}
	return &out, nil
}

// SupportAccounts lists the accounts that saved a customer's device for support.
func (s *FavoriteService) SupportAccounts(ctx context.Context, deviceID string) ([]uint, error) {
	var ids []uint
	err := s.db.WithContext(ctx).Model(&models.UserFavorite{}).
		Where("device_id = ? AND device_id IN (?)", deviceID,
			supportedDevices(s.db.WithContext(ctx).Model(&models.Device{})).Select("device_id")).
		Where("user_id IN (SELECT id FROM users WHERE business_id = ?)", models.HomeBusinessID).
		Pluck("user_id", &ids).Error
	return ids, err
}

// Add fails with gorm.ErrRecordNotFound unless the device is registered and in
// the same business.
func (s *FavoriteService) Add(ctx context.Context, businessID, userID uint, in FavoriteInput) (*models.UserFavorite, error) {
	if in.DeviceID == "" {
		return nil, errors.New("device_id is required")
	}
	var device models.Device
	if err := s.db.WithContext(ctx).Select("id").
		Where("device_id = ? AND business_id = ?", in.DeviceID, businessID).First(&device).Error; err != nil {
		return nil, err
	}
	var existing models.UserFavorite
	err := s.db.WithContext(ctx).
		Where("user_id = ? AND device_id = ?", userID, in.DeviceID).
		First(&existing).Error
	if err == nil {
		return nil, ErrFavoriteExists
	}
	if !errors.Is(err, gorm.ErrRecordNotFound) {
		return nil, err
	}
	fav := &models.UserFavorite{
		UserID:         userID,
		DeviceID:       in.DeviceID,
		DeviceName:     in.DeviceName,
		AccessPassword: in.AccessPassword,
		CreatedAt:      time.Now().UTC(),
		UpdatedAt:      time.Now().UTC(),
	}
	if err := s.db.WithContext(ctx).Create(fav).Error; err != nil {
		return nil, err
	}
	return fav, nil
}

type FavoritePatch struct {
	DeviceName     *string
	AccessPassword *string
}

func (s *FavoriteService) Update(ctx context.Context, userID uint, deviceID string, p FavoritePatch) (*models.UserFavorite, error) {
	var fav models.UserFavorite
	err := s.db.WithContext(ctx).
		Where("user_id = ? AND device_id = ?", userID, deviceID).
		First(&fav).Error
	if err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return nil, ErrFavoriteNotFound
		}
		return nil, err
	}
	if p.DeviceName != nil {
		fav.DeviceName = *p.DeviceName
	}
	if p.AccessPassword != nil {
		fav.AccessPassword = *p.AccessPassword
	}
	fav.UpdatedAt = time.Now().UTC()
	if err := s.db.WithContext(ctx).Save(&fav).Error; err != nil {
		return nil, err
	}
	return &fav, nil
}

func (s *FavoriteService) Delete(ctx context.Context, userID uint, deviceID string) error {
	res := s.db.WithContext(ctx).
		Where("user_id = ? AND device_id = ?", userID, deviceID).
		Delete(&models.UserFavorite{})
	if res.Error != nil {
		return res.Error
	}
	if res.RowsAffected == 0 {
		return ErrFavoriteNotFound
	}
	return nil
}
