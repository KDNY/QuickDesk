package handler

import (
	"encoding/json"
	"errors"
	"net/http"
	"time"

	"quickdesk/signaling/internal/httpx"
	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
)

// AdminPosCommandsHandler serves the commands for the POS on a device:
//
//	GET  /v1/admin/devices/:device_id/pos-catalog
//	POST /v1/admin/devices/:device_id/pos-commands
//	POST /v1/admin/devices/:device_id/pos-stop
//	GET  /v1/admin/pos-commands
//	GET  /v1/admin/pos-commands/:command_id
//	POST /v1/admin/pos-commands/:command_id/approve
//	POST /v1/admin/pos-commands/:command_id/cancel
//	GET  /v1/admin/pos-agent-keys
//	POST /v1/admin/pos-agent-keys
//	POST /v1/admin/pos-agent-keys/:key_id/revoke
type AdminPosCommandsHandler struct {
	commands *service.PosCommandService
	keys     *service.PosAgentKeyService
}

func NewAdminPosCommandsHandler(commands *service.PosCommandService, keys *service.PosAgentKeyService) *AdminPosCommandsHandler {
	return &AdminPosCommandsHandler{commands: commands, keys: keys}
}

func posCommandBy(c *gin.Context) service.PosCommandBy {
	return service.PosCommandBy{AdminID: middleware.MustAdminID(c), Name: middleware.CurrentAdmin(c).Username, IP: c.ClientIP()}
}

type posCommandReq struct {
	CommandID  string          `json:"command_id"`
	Action     string          `json:"action"`
	Parameters json.RawMessage `json:"parameters"`
	DryRun     bool            `json:"dry_run"`
	Agent      string          `json:"agent"`
	ExpiresIn  int             `json:"expires_in"` // seconds
}

func (h *AdminPosCommandsHandler) Create(c *gin.Context) {
	var req posCommandReq
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 256*1024)
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	if req.ExpiresIn < 0 || req.ExpiresIn > 24*3600 { // the service has the real limit; this keeps the multiplication safe
		ProblemBadRequest(c, ProblemCodeValidationFailed, "expires_in is not valid")
		return
	}
	row, err := h.commands.Create(c.Request.Context(), c.Param("device_id"), service.PosCommandInput{
		CommandID: req.CommandID, Action: req.Action, Parameters: req.Parameters, DryRun: req.DryRun, Agent: req.Agent,
		ExpiresIn: time.Duration(req.ExpiresIn) * time.Second,
	}, posCommandBy(c))
	if err != nil {
		writePosProblem(c, err)
		return
	}
	c.JSON(http.StatusAccepted, posCommandJSON(row))
}

func (h *AdminPosCommandsHandler) Get(c *gin.Context) {
	row, err := h.commands.Get(c.Request.Context(), c.Param("command_id"))
	if err != nil {
		writePosProblem(c, err)
		return
	}
	c.JSON(http.StatusOK, posCommandJSON(row))
}

func (h *AdminPosCommandsHandler) List(c *gin.Context) {
	p := ParseCursor(c)
	cur, err := DecodeCursor(p.Cursor)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	rows, total, err := h.commands.List(c.Request.Context(), service.PosCommandListParams{
		AfterID: cur.OffsetID, Limit: p.Limit + 1,
		BusinessID: parseUint(c.Query("business_id")), DeviceID: c.Query("device_id"), Status: c.Query("status"),
		KeyID: parseUint(c.Query("agent_key_id")),
	})
	if err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	next := ""
	if len(rows) > p.Limit {
		next = EncodeCursor(CursorPayload{OffsetID: rows[p.Limit-1].ID})
		rows = rows[:p.Limit]
	}
	c.JSON(http.StatusOK, NewCursorPage(posCommandItems(rows), next, total))
}

func posCommandItems(rows []models.PosCommand) []gin.H {
	items := make([]gin.H, 0, len(rows))
	for i := range rows {
		item := posCommandJSON(&rows[i])
		delete(item, "answer") // can be long; ask for the command itself
		items = append(items, item)
	}
	return items
}

func (h *AdminPosCommandsHandler) Approve(c *gin.Context) {
	row, err := h.commands.Approve(c.Request.Context(), c.Param("command_id"), posCommandBy(c))
	if err != nil {
		writePosProblem(c, err)
		return
	}
	c.JSON(http.StatusOK, posCommandJSON(row))
}

func (h *AdminPosCommandsHandler) Cancel(c *gin.Context) {
	row, err := h.commands.Cancel(c.Request.Context(), c.Param("command_id"), posCommandBy(c))
	if err != nil {
		writePosProblem(c, err)
		return
	}
	c.JSON(http.StatusOK, posCommandJSON(row))
}

func (h *AdminPosCommandsHandler) Stop(c *gin.Context) {
	if err := h.commands.Stop(c.Request.Context(), c.Param("device_id"), posCommandBy(c)); err != nil {
		writePosProblem(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"stopped": true})
}

func (h *AdminPosCommandsHandler) Catalog(c *gin.Context) {
	catalog, err := h.commands.Catalog(c.Request.Context(), c.Param("device_id"), middleware.CurrentAdmin(c).Username)
	if err != nil {
		writePosProblem(c, err)
		return
	}
	c.JSON(http.StatusOK, catalog)
}

func writePosProblem(c *gin.Context, err error) {
	switch {
	case errors.Is(err, gorm.ErrRecordNotFound):
		ProblemNotFound(c, ProblemCodeNotFound, "No such device, command, key or conversation")
	case errors.Is(err, service.ErrPosBadCommand):
		ProblemBadRequest(c, ProblemCodeValidationFailed, err.Error())
	case errors.Is(err, service.ErrPosTooMany):
		ProblemTooManyRequests(c, ProblemCodeRateLimited, err.Error(), 0)
	case errors.Is(err, service.ErrPosChatOthers):
		ProblemForbidden(c, ProblemCodeForbidden, err.Error())
	case errors.Is(err, service.ErrPosChatBusy), errors.Is(err, service.ErrPosChatMany), errors.Is(err, service.ErrPosChatOver):
		ProblemConflict(c, ProblemCodeConflict, err.Error())
	case errors.Is(err, service.ErrPosChatOff), errors.Is(err, service.ErrPosOff), errors.Is(err, service.ErrPosSwitchedOff), errors.Is(err, service.ErrPosBusinessOff):
		ProblemConflict(c, httpx.CodeFeatureOff, err.Error())
	case errors.Is(err, service.ErrPosNoPos):
		ProblemConflict(c, httpx.CodeNoPos, err.Error())
	case errors.Is(err, service.ErrPosCommandExists), errors.Is(err, service.ErrPosFinished), errors.Is(err, service.ErrPosStopping),
		errors.Is(err, service.ErrPosDryRunSent), errors.Is(err, service.ErrPosNotPlanned):
		ProblemConflict(c, ProblemCodeConflict, err.Error())
	case errors.Is(err, service.ErrPosNotDelivered), errors.Is(err, service.ErrPosNoAnswer), errors.Is(err, service.ErrPosBadAnswer),
		errors.Is(err, errPosAnswerTooBig):
		WriteProblem(c, http.StatusFailedDependency, httpx.CodePosNoAnswer, "The POS did not answer", err.Error())
	default:
		ProblemInternal(c, err.Error())
	}
}

func posCommandJSON(r *models.PosCommand) gin.H {
	// An action this server doesn't know has no title, and counts as a change.
	tool, _ := service.FindPosTool(r.Action)
	var answer struct {
		Warnings json.RawMessage `json:"warnings"`
	}
	_ = json.Unmarshal([]byte(r.Answer), &answer)
	return gin.H{
		"title": tool.Title, "changes_data": tool.ChangesData, "store_approval": tool.StoreApproval, "warnings": answer.Warnings,
		"agent_key_id": r.AgentKeyID,
		"id":           r.ID, "command_id": r.CommandID, "business_id": r.BusinessID, "device_id": r.DeviceID, "restaurant_id": r.RestaurantID,
		"action": r.Action, "dry_run": r.DryRun, "parameters": rawJSON(r.Parameters),
		"requested_by": r.RequestedBy, "agent": r.Agent, "approved_by": r.ApprovedBy,
		"status": r.Status, "final": r.FinishedAt != nil, "error": r.ErrorCode, "message": r.Message, "answer": rawJSON(r.Answer),
		"cancel_requested_by": r.CancelBy, "approved_at": r.ApprovedAt,
		"created_at": r.CreatedAt, "expires_at": r.ExpiresAt, "finished_at": r.FinishedAt,
	}
}

type posAgentKeyReq struct {
	DeviceID    string `json:"device_id"`
	Name        string `json:"name"`
	ExpiresDays int    `json:"expires_days"`
}

// CreateKey answers with the key itself, this once.
func (h *AdminPosCommandsHandler) CreateKey(c *gin.Context) {
	var req posAgentKeyReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	row, key, err := h.keys.Create(c.Request.Context(), req.DeviceID, req.Name, req.ExpiresDays, posCommandBy(c))
	if err != nil {
		writePosProblem(c, err)
		return
	}
	item := posAgentKeyJSON(row)
	item["key"] = key
	c.JSON(http.StatusCreated, item)
}

func (h *AdminPosCommandsHandler) ListKeys(c *gin.Context) {
	rows, err := h.keys.List(c.Request.Context())
	if err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	items := make([]gin.H, 0, len(rows))
	for i := range rows {
		items = append(items, posAgentKeyJSON(&rows[i]))
	}
	c.JSON(http.StatusOK, gin.H{"items": items})
}

func (h *AdminPosCommandsHandler) RevokeKey(c *gin.Context) {
	row, err := h.keys.Revoke(c.Request.Context(), parseUint(c.Param("key_id")), posCommandBy(c))
	if err != nil {
		writePosProblem(c, err)
		return
	}
	c.JSON(http.StatusOK, posAgentKeyJSON(row))
}

func posAgentKeyJSON(k *models.PosAgentKey) gin.H {
	return gin.H{
		"id": k.ID, "name": k.Name, "last4": k.Last4, "admin": k.AdminName, "business_id": k.BusinessID, "device_id": k.DeviceID,
		"restaurant_id": k.RestaurantID, "created_at": k.CreatedAt, "expires_at": k.ExpiresAt, "last_used_at": k.LastUsedAt, "revoked_at": k.RevokedAt,
	}
}

// rawJSON is null for a text that is empty or can't be decrypted any more.
func rawJSON(text string) interface{} {
	if !json.Valid([]byte(text)) {
		return nil
	}
	return json.RawMessage(text)
}

// posJSON is null for a device that has not reported a Main POS.
func posJSON(d *models.Device) interface{} {
	if d.PosDeviceID == "" {
		return nil
	}
	return gin.H{"restaurant_id": d.PosRestaurantID, "device_id": d.PosDeviceID, "remote_commands": d.PosRemoteCommands, "stopping": d.PosStopAt != nil}
}
