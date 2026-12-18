package models

import "time"

// UserDevice records the binding relationship between a user and a device.
// Created when the user binds/takes over a device (POST /v1/me/devices) and
// flipped to status=false on unbind or takeover. `remark` lets a user label
// devices they've connected to (e.g. "mom's laptop") without affecting the
// device's own display name.
//
// restaurant_name / station_name are the names this account typed over the
// ones the device reports (empty = show what the device reports). They live here
// and not on devices, so a heartbeat can never overwrite them. A favorite the
// account does not own keeps its names here too, with status=false.
type UserDevice struct {
	ID            uint      `gorm:"primaryKey" json:"id"`
	UserID        uint      `gorm:"not null;uniqueIndex:idx_user_device;index" json:"user_id"`
	DeviceID      string    `gorm:"size:9;not null;uniqueIndex:idx_user_device;index" json:"device_id"`
	Remark        string    `gorm:"size:128" json:"remark"`
	FirstBoundAt  time.Time `json:"first_bound_at"`
	LastConnectAt time.Time `json:"last_connect_at"`
	ConnectCount  int       `gorm:"default:0" json:"connect_count"`
	Status        bool      `gorm:"not null;default:true" json:"status"` // true = active binding, false = unbound/taken-over

	RestaurantName string `gorm:"size:128;not null;default:''" json:"restaurant_name"`
	StationName    string `gorm:"size:128;not null;default:''" json:"station_name"`

	CreatedAt time.Time `json:"created_at"`
	UpdatedAt time.Time `json:"updated_at"`

	// Preload target.
	User User `gorm:"foreignKey:UserID" json:"user,omitempty"`
}

func (UserDevice) TableName() string { return "user_devices" }
