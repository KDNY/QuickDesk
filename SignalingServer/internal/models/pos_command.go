package models

import "time"

// PosCommandStatus is where a command stands. The first four are not final.
type PosCommandStatus string

const (
	PosCommandPlanned   PosCommandStatus = "PLANNED"   // an AI agent asks for it; an administrator has to approve it
	PosCommandQueued    PosCommandStatus = "QUEUED"    // the POS does not have it
	PosCommandSent      PosCommandStatus = "SENT"      // the POS may have it; how it ended is not known yet
	PosCommandWaiting   PosCommandStatus = "WAITING"   // a manager of the store has to approve it on the tablet
	PosCommandSucceeded PosCommandStatus = "SUCCEEDED" // done; for a dry run: it would work
	PosCommandRejected  PosCommandStatus = "REJECTED"  // refused, nothing was changed
	PosCommandCancelled PosCommandStatus = "CANCELLED" // it never ran and never will
	PosCommandExpired   PosCommandStatus = "EXPIRED"   // it never ran and never will
	PosCommandUnknown   PosCommandStatus = "UNKNOWN"   // the tablet never told how it ended
)

// PosCommandOpen are the statuses the queue works on. A planned command is not
// final either, but nothing happens to it until somebody approves it.
var PosCommandOpen = []PosCommandStatus{PosCommandQueued, PosCommandSent, PosCommandWaiting}

// PosCommand is one command for the POS on a device: the queue and the history
// in one table. See docs/pos-commands.md.
type PosCommand struct {
	ID        uint   `gorm:"primaryKey"`
	CommandID string `gorm:"size:100;not null;uniqueIndex"`

	// Where it goes, as it was when the command was made. If the device has moved
	// since, the command is not sent.
	BusinessID   uint   `gorm:"not null;index"`
	DeviceID     string `gorm:"size:9;not null;index"`
	RestaurantID string `gorm:"size:128;not null"`
	PosDeviceID  string `gorm:"size:128;not null"`

	Action string `gorm:"size:100;not null"`
	DryRun bool   `gorm:"not null;default:false"`
	// What was asked and answered can name guests, so it is encrypted like the
	// access codes.
	Parameters string `gorm:"type:text;not null;serializer:accesscode"`
	Answer     string `gorm:"type:text;not null;default:'';serializer:accesscode"`
	Message    string `gorm:"type:text;not null;default:'';serializer:accesscode"`

	AdminID     uint   `gorm:"not null"`
	RequestedBy string `gorm:"size:100;not null"`
	Agent       string `gorm:"size:100;not null;default:''"`
	AgentKeyID  uint   `gorm:"not null;default:0;index"` // the PosAgentKey it came with; 0 = an administrator's own session

	// Who approved a planned command, and when.
	ApprovedBy string `gorm:"size:100;not null;default:''"`
	ApprovedAt *time.Time

	Status    PosCommandStatus `gorm:"size:20;not null;index"`
	ErrorCode string           `gorm:"size:50;not null;default:''"`
	CancelBy  string           `gorm:"size:100;not null;default:''"` // who asked to cancel it; '' = nobody

	ExpiresAt time.Time `gorm:"not null"` // it is not started after this
	// The last moment the POS can still start what was sent. Nil = never sent.
	SignedUntil *time.Time
	NextAt      time.Time `gorm:"not null"` // don't ask the POS again before this
	CreatedAt   time.Time
	FinishedAt  *time.Time
}

func (PosCommand) TableName() string { return "pos_commands" }
