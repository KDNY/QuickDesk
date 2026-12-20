package models

import "time"

// UserFavorite records a user's favorite (bookmarked) device for quick access.
type UserFavorite struct {
	ID             uint      `gorm:"primaryKey" json:"id"`
	UserID         uint      `gorm:"not null;index;uniqueIndex:uq_user_favorite" json:"user_id"`
	DeviceID       string    `gorm:"size:9;not null;index;uniqueIndex:uq_user_favorite" json:"device_id"`
	DeviceName     string    `gorm:"size:100" json:"device_name"`                            // user-defined label/remark
	AccessPassword string    `gorm:"type:text;serializer:accesscode" json:"access_password"` // for quick-connect; encrypted in the database
	CreatedAt      time.Time `json:"created_at"`
	UpdatedAt      time.Time `json:"updated_at"`

	// BelongsTo
	User User `gorm:"foreignKey:UserID" json:"user,omitempty"`
}

// TableName overrides the default table name.
func (UserFavorite) TableName() string {
	return "user_favorites"
}
