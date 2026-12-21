package models

import "time"

// HomeBusinessID is the owner's own business. Rows from before businesses
// existed belong to it, and it can't be turned off or deleted.
const HomeBusinessID uint = 1

// Business is one customer of this server. Every account and device belongs to
// exactly one.
type Business struct {
	ID     uint   `gorm:"primaryKey" json:"id"`
	Name   string `gorm:"size:100;not null;uniqueIndex" json:"name"`
	Status bool   `gorm:"not null" json:"status"` // false: turned off, every request refused
	// Nil means no limit.
	DeviceLimit *int `json:"device_limit"`
	// Lets the home business connect to these devices with their access code.
	AllowSupport bool `gorm:"not null" json:"allow_support"`
	// Lets its accounts sign in on the web page, with their password and no key.
	WebAccess bool `gorm:"not null" json:"web_access"`

	BusinessFeatures

	CreatedAt time.Time `json:"created_at"`
	UpdatedAt time.Time `json:"updated_at"`
}

// BusinessFeatures are the switches of the business that owns the device being
// controlled. They only take features away; they never turn one on that staff
// left off on the device.
type BusinessFeatures struct {
	RemoteControl    bool `gorm:"not null" json:"remote_control"` // false: view only
	FileTransfer     bool `gorm:"not null" json:"file_transfer"`
	Clipboard        bool `gorm:"not null" json:"clipboard"`
	AITools          bool `gorm:"column:ai_tools;not null" json:"ai_tools"`
	SessionRecording bool `gorm:"not null" json:"session_recording"`
	DevicesView      bool `gorm:"not null" json:"devices_view"`
}

func (Business) TableName() string { return "businesses" }

// BusinessKey is an app key (X-API-Key) of a business. Requests are
// checked against its hash. The key itself is kept encrypted, so a super admin
// can show its QR code or email it again.
type BusinessKey struct {
	ID         uint   `gorm:"primaryKey" json:"id"`
	BusinessID uint   `gorm:"not null;index" json:"business_id"`
	Label      string `gorm:"size:100;not null" json:"label"`
	KeyHash    string `gorm:"size:64;not null;uniqueIndex" json:"-"` // hex SHA-256
	// Encrypted in the database; see package accesscode. Empty for a key from
	// before it was kept, until a device uses that key.
	Secret     string     `gorm:"type:text;not null;serializer:accesscode" json:"-"`
	CanShow    bool       `gorm:"-" json:"can_show"` // Secret is there
	Last4      string     `gorm:"column:last4;size:4;not null" json:"last4"`
	Status     bool       `gorm:"not null" json:"status"`
	LastUsedAt *time.Time `json:"last_used_at"`
	CreatedAt  time.Time  `json:"created_at"`
}

func (BusinessKey) TableName() string { return "business_keys" }
