package models

import "time"

// PosAgentKey lets one AI agent work with the POS of one restaurant, through
// the MCP server. It can read, test, and plan changes; approving a plan takes
// an administrator's own session. The key itself is shown once and not stored.
type PosAgentKey struct {
	ID      uint   `gorm:"primaryKey"`
	Name    string `gorm:"size:100;not null"` // the agent, as the records and the tablet show it
	KeyHash string `gorm:"size:64;not null;uniqueIndex"`
	Last4   string `gorm:"size:4;not null"`
	// A conversation in the Command Center: nobody has the key, and it opens
	// nothing. See PosChatTurn.
	Chat bool `gorm:"not null;default:false"`

	// The person behind it. It works only while they are an active super admin.
	AdminID   uint   `gorm:"not null"`
	AdminName string `gorm:"size:100;not null"`

	// Where it works. Once the device has another POS or business, nowhere.
	BusinessID   uint   `gorm:"not null"`
	DeviceID     string `gorm:"size:9;not null"`
	RestaurantID string `gorm:"size:128;not null"`
	PosDeviceID  string `gorm:"size:128;not null"`

	CreatedAt  time.Time
	ExpiresAt  time.Time `gorm:"not null"`
	LastUsedAt *time.Time
	RevokedAt  *time.Time
}

func (PosAgentKey) TableName() string { return "pos_agent_keys" }
