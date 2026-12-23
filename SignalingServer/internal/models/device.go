package models

import "time"

// Device represents a QuickDesk host device.
//
// Schema notes (see docs/dev/信令服务器API重构方案.md §4):
//   - `online` is NOT a column — it's derived at read time from Redis
//     presence keys (`qd:presence:device:{id}:hb` +
//     `qd:presence:device:{id}:ws:*`).
//   - API-level `logged_in` returned to clients is DERIVED:
//     logged_in = devices.logged_in AND (Redis online)
//     The column itself stores the *user intent* (bound and not explicitly
//     logged out); it flips only on explicit user actions (bind / unbind /
//     session logout) and never on WS connect/disconnect.
//   - `device_secret` itself is never persisted in cleartext. Only its
//     argon2id hash lives here; the plaintext is shown once to the host
//     during POST /v1/devices:provision or a rotate.
type Device struct {
	ID                 uint   `gorm:"primaryKey" json:"id"`
	DeviceID           string `gorm:"uniqueIndex;size:9;not null" json:"device_id"`    // 9-digit public ID
	DeviceUUID         string `gorm:"uniqueIndex;size:64;not null" json:"device_uuid"` // hardware-bound UUID
	DeviceSecretHash   string `gorm:"size:128;not null;default:''" json:"-"`           // argon2id(device_secret)
	MachineFingerprint string `gorm:"size:128;default:''" json:"-"`                    // last-seen machine fingerprint (anti-clone)
	OS                 string `gorm:"size:32" json:"os"`
	OSVersion          string `gorm:"size:32" json:"os_version"`
	AppVersion         string `gorm:"size:32" json:"app_version"`

	// The business whose key the device uses; see models.Business.
	BusinessID uint `gorm:"not null;default:1;index" json:"business_id"`

	// Ownership. Nil when the device is unbound (or user was deleted).
	UserID     *uint  `gorm:"index" json:"user_id"`
	DeviceName string `gorm:"size:128" json:"device_name"`
	// Reported by the device itself (heartbeat); shown in the support app's
	// client list and kept while the device is offline.
	RestaurantName string `gorm:"size:128;not null;default:''" json:"restaurant_name"`
	StationName    string `gorm:"size:128;not null;default:''" json:"station_name"`
	// Its app obeys the feature switches of its business. The app says so in a
	// heartbeat; false means it needs the update.
	FollowsFeatures bool `gorm:"not null;default:false" json:"follows_features"`
	// The DialPOS Main POS on this device, as its app last reported it. All empty
	// = it has none. See PosCommand.
	PosRestaurantID   string `gorm:"size:128;not null;default:''" json:"-"`
	PosDeviceID       string `gorm:"size:128;not null;default:''" json:"-"`
	PosRemoteCommands bool   `gorm:"not null;default:false" json:"-"`
	// An emergency stop that the POS has not confirmed yet, and who asked for it.
	PosStopAt *time.Time `json:"-"`
	PosStopBy string     `gorm:"size:100;not null;default:''" json:"-"`
	// Encrypted in the database; see package accesscode.
	AccessCode string `gorm:"type:text;serializer:accesscode" json:"access_code"`

	// User intent — set true on POST /v1/me/devices, cleared on
	// DELETE /v1/me/devices/:id/session or DELETE /v1/me/devices/:id.
	LoggedIn bool `gorm:"column:logged_in;not null;default:false" json:"logged_in"`

	LastSeenAt time.Time `json:"last_seen_at"`
	CreatedAt  time.Time `json:"created_at"`
	UpdatedAt  time.Time `json:"updated_at"`

	// Preload target.
	User User `gorm:"foreignKey:UserID" json:"user,omitempty"`
}

func (Device) TableName() string { return "devices" }
