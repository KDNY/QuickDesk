package handler

import (
	"net/http"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
)

// AdminPosChatsHandler serves the conversations of the Command Center:
//
//	GET  /v1/admin/pos-chats
//	POST /v1/admin/pos-chats
//	GET  /v1/admin/pos-chats/:chat_id
//	POST /v1/admin/pos-chats/:chat_id/questions
type AdminPosChatsHandler struct{ chats *service.PosChatService }

func NewAdminPosChatsHandler(chats *service.PosChatService) *AdminPosChatsHandler {
	return &AdminPosChatsHandler{chats: chats}
}

type posChatReq struct {
	DeviceID string `json:"device_id"`
	Question string `json:"question"`
}

func readPosChat(c *gin.Context) (posChatReq, bool) {
	var req posChatReq
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 64*1024)
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return req, false
	}
	return req, true
}

func (h *AdminPosChatsHandler) Start(c *gin.Context) {
	req, ok := readPosChat(c)
	if !ok {
		return
	}
	k, turn, err := h.chats.Start(c.Request.Context(), req.DeviceID, req.Question, posCommandBy(c))
	if err != nil {
		writePosProblem(c, err)
		return
	}
	c.JSON(http.StatusAccepted, h.json(&service.PosChat{Key: *k, Turns: []models.PosChatTurn{*turn}}))
}

func (h *AdminPosChatsHandler) Ask(c *gin.Context) {
	req, ok := readPosChat(c)
	if !ok {
		return
	}
	turn, err := h.chats.Ask(c.Request.Context(), parseUint(c.Param("chat_id")), req.Question, posCommandBy(c))
	if err != nil {
		writePosProblem(c, err)
		return
	}
	c.JSON(http.StatusAccepted, posChatTurnJSON(turn))
}

func (h *AdminPosChatsHandler) Get(c *gin.Context) {
	chat, err := h.chats.Get(c.Request.Context(), parseUint(c.Param("chat_id")))
	if err != nil {
		writePosProblem(c, err)
		return
	}
	c.JSON(http.StatusOK, h.json(chat))
}

// List also says which AI there is, empty for none.
func (h *AdminPosChatsHandler) List(c *gin.Context) {
	p := ParseCursor(c)
	cur, err := DecodeCursor(p.Cursor)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	rows, total, err := h.chats.List(c.Request.Context(), c.Query("device_id"), cur.OffsetID, p.Limit+1)
	if err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	next := ""
	if len(rows) > p.Limit {
		next = EncodeCursor(CursorPayload{OffsetID: rows[p.Limit-1].Key.ID})
		rows = rows[:p.Limit]
	}
	items := make([]gin.H, 0, len(rows))
	for i := range rows {
		item := h.json(&rows[i])
		delete(item, "commands")
		delete(item, "questions")
		item["first_question"] = ""
		if len(rows[i].Turns) > 0 {
			item["first_question"] = rows[i].Turns[0].Question
		}
		items = append(items, item)
	}
	c.JSON(http.StatusOK, struct {
		CursorPage
		AI string `json:"ai"`
	}{NewCursorPage(items, next, total), h.chats.AI()})
}

func (h *AdminPosChatsHandler) json(chat *service.PosChat) gin.H {
	turns := make([]gin.H, 0, len(chat.Turns))
	for i := range chat.Turns {
		turns = append(turns, posChatTurnJSON(&chat.Turns[i]))
	}
	k := &chat.Key
	return gin.H{
		"id": k.ID, "device_id": k.DeviceID, "business_id": k.BusinessID, "restaurant_id": k.RestaurantID,
		"admin": k.AdminName, "admin_id": k.AdminID, "created_at": k.CreatedAt, "closes_at": k.CreatedAt.Add(service.PosChatLife),
		"questions": turns, "commands": posCommandItems(chat.Commands),
	}
}

func posChatTurnJSON(t *models.PosChatTurn) gin.H {
	return gin.H{
		"id": t.ID, "question": t.Question, "answer": t.Answer, "status": t.Status, "problem": t.Problem, "steps": rawJSON(t.Steps), "ai": t.Model,
		"input_tokens": t.InputTokens, "output_tokens": t.OutputTokens, "created_at": t.CreatedAt, "finished_at": t.FinishedAt,
	}
}
