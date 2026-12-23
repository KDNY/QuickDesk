package handler

import (
	"context"
	"encoding/json"
	"errors"
	"sync"

	"quickdesk/signaling/internal/service"

	"github.com/google/uuid"
)

// Commands for the POS go over the host's signaling connection; the app on the
// device hands them to DialPOS. See docs/pos-commands.md in the repository root.
const (
	posCommandType       = "pos_command"
	posCommandResultType = "pos_command_result"
	// The app allows 256 KB of text; as UTF-8 that can be more bytes.
	posAnswerMax = 1024 * 1024
)

var errPosAnswerTooBig = errors.New("the POS's answer is too long")

type posResult struct {
	ID    string `json:"id"`
	Body  string `json:"body"`
	Error string `json:"error"`
}

// posAnswers are the deliveries on one host connection that wait for an answer.
// They live on the connection, so no other connection can answer them.
type posAnswers struct {
	mu   sync.Mutex
	wait map[string]chan posResult
}

func (p *posAnswers) add(id string) chan posResult {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.wait == nil {
		p.wait = map[string]chan posResult{}
	}
	ch := make(chan posResult, 1)
	p.wait[id] = ch
	return ch
}

func (p *posAnswers) remove(id string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	delete(p.wait, id)
}

// take hands an answer to whoever waits for it. The first one counts.
func (p *posAnswers) take(raw []byte) {
	var r posResult
	if err := json.Unmarshal(raw, &r); err != nil {
		return
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if ch := p.wait[r.ID]; ch != nil {
		delete(p.wait, r.ID)
		ch <- r
	}
}

func (h *RealtimeHandler) signalHost(deviceID string) *signalConn {
	h.signalMu.RLock()
	defer h.signalMu.RUnlock()
	return h.signalHosts[deviceID]
}

// HostConnected implements service.PosHost.
func (h *RealtimeHandler) HostConnected(deviceID string) bool { return h.signalHost(deviceID) != nil }

// AskHost implements service.PosHost.
func (h *RealtimeHandler) AskHost(ctx context.Context, deviceID, request string) (string, error) {
	host := h.signalHost(deviceID)
	if host == nil {
		return "", service.ErrPosNotDelivered
	}
	id := uuid.NewString()
	answer := host.pos.add(id)
	defer host.pos.remove(id)
	if !host.send(mustMarshal(map[string]interface{}{
		"type": posCommandType, "session_id": host.sessionID, "id": id, "body": request,
	})) {
		return "", service.ErrPosNotDelivered
	}
	select {
	case r := <-answer:
		switch {
		case r.Error == "NOT_DELIVERED":
			return "", service.ErrPosNotDelivered
		case r.Error != "":
			return "", service.ErrPosNoAnswer
		case len(r.Body) > posAnswerMax:
			return "", errPosAnswerTooBig
		}
		return r.Body, nil
	case <-host.done:
	case <-ctx.Done():
	}
	// The frame may already have gone out, so it is not "not delivered".
	return "", service.ErrPosNoAnswer
}
