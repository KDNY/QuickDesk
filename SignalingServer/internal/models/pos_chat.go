package models

import "time"

type PosChatStatus string

const (
	PosChatRunning PosChatStatus = "RUNNING"
	PosChatDone    PosChatStatus = "DONE"
	PosChatFailed  PosChatStatus = "FAILED" // Problem says why; commands made before that stay as they are
)

// PosChatTurn is one question in the Command Center, with what the AI did and
// answered. A conversation is a PosAgentKey with Chat set, so its commands are
// the ones with that agent_key_id. See docs/pos-command-center.md.
type PosChatTurn struct {
	ID         uint `gorm:"primaryKey"`
	KeyID      uint `gorm:"not null;index"`
	BusinessID uint `gorm:"not null;index"`

	Question string `gorm:"type:text;not null;serializer:accesscode"`
	Answer   string `gorm:"type:text;not null;default:'';serializer:accesscode"`
	// What the AI is shown again with the next question, in its own format.
	Items string `gorm:"type:text;not null;default:'';serializer:accesscode"`
	// The tools it used: [{"tool","command_id","problem"}].
	Steps string `gorm:"type:text;not null;default:'[]'"`

	Status       PosChatStatus `gorm:"size:20;not null;index"`
	Problem      string        `gorm:"size:300;not null;default:''"`
	Model        string        `gorm:"size:100;not null"` // "OpenAI gpt-…"
	InputTokens  int           `gorm:"not null;default:0"`
	OutputTokens int           `gorm:"not null;default:0"`
	CreatedAt    time.Time
	FinishedAt   *time.Time
}

func (PosChatTurn) TableName() string { return "pos_chat_turns" }
