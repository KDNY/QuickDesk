package handler

import (
	"errors"
	"fmt"
	"net/http"

	"quickdesk/signaling/internal/httpx"
	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
)

// AdminBusinessesHandler serves /v1/admin/businesses/*: the businesses that use
// this server, their app keys and feature switches.
type AdminBusinessesHandler struct {
	businesses *service.BusinessService
	devices    *service.DeviceService
	realtime   *RealtimeHandler
	tokens     *service.TokenService
	bus        *service.EventBus
	audit      *service.AuditService
	emails     *service.KeyEmailService
}

func NewAdminBusinessesHandler(
	businesses *service.BusinessService,
	devices *service.DeviceService,
	realtime *RealtimeHandler,
	tokens *service.TokenService,
	bus *service.EventBus,
	audit *service.AuditService,
	emails *service.KeyEmailService,
) *AdminBusinessesHandler {
	return &AdminBusinessesHandler{businesses: businesses, devices: devices, realtime: realtime, tokens: tokens, bus: bus, audit: audit, emails: emails}
}

// List handles GET /v1/admin/businesses.
func (h *AdminBusinessesHandler) List(c *gin.Context) {
	items, err := h.businesses.List(c.Request.Context())
	if err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": items, "can_email": h.emails.Enabled()})
}

// Create handles POST /v1/admin/businesses. Fields left out get their default:
// everything on, no device limit.
func (h *AdminBusinessesHandler) Create(c *gin.Context) {
	form := service.NewBusinessForm()
	if err := c.ShouldBindJSON(&form); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	b, key, err := h.businesses.Create(c.Request.Context(), form)
	if err != nil {
		writeBusinessProblem(c, err)
		return
	}
	h.log(c, "business.create", b.ID, describe(b))
	c.JSON(http.StatusCreated, gin.H{"business": b, "key": key})
}

// Patch handles PATCH /v1/admin/businesses/:id. Fields left out stay as they
// are; device_limit null removes the limit. Turning a business off signs its
// accounts out and takes its devices offline.
func (h *AdminBusinessesHandler) Patch(c *gin.Context) {
	before, ok := h.businesses.Get(parseUint(c.Param("id")))
	if !ok {
		writeBusinessProblem(c, service.ErrBusinessNotFound)
		return
	}
	form := service.FormOf(before)
	if err := c.ShouldBindJSON(&form); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	b, err := h.businesses.Update(c.Request.Context(), before.ID, form)
	if err != nil {
		writeBusinessProblem(c, err)
		return
	}
	h.log(c, "business.update", b.ID, describe(before)+" -> "+describe(b))
	if !b.Status {
		if err := h.disconnect(c, b.ID); err != nil {
			ProblemInternal(c, "The business is off, but its accounts could not be signed out. Save it again: "+err.Error())
			return
		}
	}
	c.JSON(http.StatusOK, b)
}

// Delete handles DELETE /v1/admin/businesses/:id. The body repeats the name.
func (h *AdminBusinessesHandler) Delete(c *gin.Context) {
	var req struct {
		Name string `json:"name" binding:"required"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	id := parseUint(c.Param("id"))
	if err := h.businesses.Delete(c.Request.Context(), id, req.Name); err != nil {
		writeBusinessProblem(c, err)
		return
	}
	h.log(c, "business.delete", id, req.Name)
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

// ListKeys handles GET /v1/admin/businesses/:id/keys.
func (h *AdminBusinessesHandler) ListKeys(c *gin.Context) {
	keys, err := h.businesses.Keys(c.Request.Context(), parseUint(c.Param("id")))
	if err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": keys})
}

// CreateKey handles POST /v1/admin/businesses/:id/keys.
func (h *AdminBusinessesHandler) CreateKey(c *gin.Context) {
	var req struct {
		Label string `json:"label"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	row, key, err := h.businesses.CreateKey(c.Request.Context(), parseUint(c.Param("id")), req.Label)
	if err != nil {
		writeBusinessProblem(c, err)
		return
	}
	h.log(c, "business.key.create", row.BusinessID, fmt.Sprintf("key %d, %s", row.ID, row.Label))
	c.JSON(http.StatusCreated, gin.H{"item": row, "key": key})
}

// PatchKey handles PATCH /v1/admin/businesses/:id/keys/:key_id.
func (h *AdminBusinessesHandler) PatchKey(c *gin.Context) {
	var req struct {
		Label  *string `json:"label"`
		Status *bool   `json:"status"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	row, err := h.businesses.UpdateKey(c.Request.Context(), parseUint(c.Param("id")), parseUint(c.Param("key_id")), req.Label, req.Status)
	if err != nil {
		writeBusinessProblem(c, err)
		return
	}
	h.log(c, "business.key.update", row.BusinessID, fmt.Sprintf("key %d, %s, on=%t", row.ID, row.Label, row.Status))
	c.JSON(http.StatusOK, row)
}

// DeleteKey handles DELETE /v1/admin/businesses/:id/keys/:key_id. The key must
// be off.
func (h *AdminBusinessesHandler) DeleteKey(c *gin.Context) {
	row, err := h.businesses.DeleteKey(c.Request.Context(), parseUint(c.Param("id")), parseUint(c.Param("key_id")))
	if err != nil {
		writeBusinessProblem(c, err)
		return
	}
	h.log(c, "business.key.delete", row.BusinessID, fmt.Sprintf("key %d, %s, ends in %s", row.ID, row.Label, row.Last4))
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

// RevealKey handles POST /v1/admin/businesses/:id/keys/:key_id/reveal: returns
// the whole key for its QR code. POST, so only super admins can and nothing
// caches it.
func (h *AdminBusinessesHandler) RevealKey(c *gin.Context) {
	id, keyID := parseUint(c.Param("id")), parseUint(c.Param("key_id"))
	key, err := h.businesses.RevealKey(c.Request.Context(), id, keyID)
	if err != nil {
		writeBusinessProblem(c, err)
		return
	}
	h.log(c, "business.key.reveal", id, fmt.Sprintf("key %d", keyID))
	c.JSON(http.StatusOK, gin.H{"key": key})
}

// EmailKey handles POST /v1/admin/businesses/:id/key-emails: sends the key the
// admin has on screen to the business.
func (h *AdminBusinessesHandler) EmailKey(c *gin.Context) {
	var req struct {
		Key   string `json:"key" binding:"required"`
		Email string `json:"email" binding:"required"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	to, err := service.ParseEmail(req.Email)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	b, ok := h.businesses.Get(parseUint(c.Param("id")))
	if !ok {
		writeBusinessProblem(c, service.ErrBusinessNotFound)
		return
	}
	row, err := h.businesses.KeyRow(b.ID, req.Key)
	if err != nil {
		writeBusinessProblem(c, err)
		return
	}
	if err := h.emails.Send(c.Request.Context(), to, b.Name, req.Key); err != nil {
		h.log(c, "business.key.email_failed", b.ID, fmt.Sprintf("key %d to %s", row.ID, to))
		writeBusinessProblem(c, err)
		return
	}
	h.log(c, "business.key.email", b.ID, fmt.Sprintf("key %d to %s", row.ID, to))
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

// MoveDevice handles POST /v1/admin/devices/:device_id/business.
func (h *AdminBusinessesHandler) MoveDevice(c *gin.Context) {
	var req struct {
		BusinessID uint `json:"business_id" binding:"required"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	deviceID := c.Param("device_id")
	owner, moved, err := h.devices.MoveToBusiness(c.Request.Context(), deviceID, req.BusinessID)
	if err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			ProblemNotFound(c, ProblemCodeDeviceNotFound, "Device not found")
			return
		}
		writeBusinessProblem(c, err)
		return
	}
	if moved {
		h.realtime.DropDevices([]string{deviceID})
		if owner != nil {
			h.bus.Publish(c.Request.Context(), service.Event{
				Type:     service.EventDeviceOwnershipLost,
				UserID:   *owner,
				DeviceID: deviceID,
				Data:     map[string]interface{}{"device_id": deviceID, "reason": "admin_move"},
			})
		}
		h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), middleware.CurrentAdmin(c).Username,
			"device.move", "device", deviceID, fmt.Sprintf("to business %d", req.BusinessID), c.ClientIP())
	}
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

// disconnect signs out every account of a business that is off and closes its
// devices' connections.
func (h *AdminBusinessesHandler) disconnect(c *gin.Context, id uint) error {
	users, devices, err := h.businesses.Members(c.Request.Context(), id)
	if err != nil {
		return err
	}
	h.realtime.DropDevices(devices)
	for _, uid := range users {
		h.tokens.RevokeAllForSubject(c.Request.Context(), service.ScopeUser, uid)
		h.bus.Publish(c.Request.Context(), service.Event{
			Type:   service.EventSessionRevoked,
			UserID: uid,
			Data:   map[string]interface{}{"reason": "business_off"},
		})
	}
	return nil
}

func (h *AdminBusinessesHandler) log(c *gin.Context, action string, id uint, details string) {
	h.audit.Log(c.Request.Context(), middleware.MustAdminID(c), middleware.CurrentAdmin(c).Username,
		action, "business", formatUint(id), details, c.ClientIP())
}

// describe is what the audit log keeps of a business.
func describe(b models.Business) string {
	limit := "none"
	if b.DeviceLimit != nil {
		limit = fmt.Sprint(*b.DeviceLimit)
	}
	return fmt.Sprintf("%s: on=%t limit=%s support=%t web=%t control=%t files=%t clipboard=%t ai=%t recording=%t devices_view=%t",
		b.Name, b.Status, limit, b.AllowSupport, b.WebAccess, b.RemoteControl, b.FileTransfer, b.Clipboard, b.AITools, b.SessionRecording, b.DevicesView)
}

func writeBusinessProblem(c *gin.Context, err error) {
	switch {
	case errors.Is(err, service.ErrBusinessNotFound):
		ProblemNotFound(c, ProblemCodeNotFound, "Business not found")
	case errors.Is(err, gorm.ErrRecordNotFound):
		ProblemNotFound(c, ProblemCodeNotFound, "Key not found")
	case errors.Is(err, service.ErrBusinessNameEmpty), errors.Is(err, service.ErrDeviceLimitValue):
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
	case errors.Is(err, service.ErrKeyInvalid), errors.Is(err, service.ErrKeyOff), errors.Is(err, service.ErrKeyNotKept),
		errors.Is(err, service.ErrKeyIsOn), errors.Is(err, service.ErrLastKey):
		ProblemConflict(c, ProblemCodeConflict, err.Error())
	case errors.Is(err, service.ErrEmailOff):
		ProblemConflict(c, "EMAIL_OFF", err.Error())
	case errors.Is(err, service.ErrEmailFailed):
		// Not 502: a proxy like Cloudflare replaces that with its own page.
		WriteProblem(c, http.StatusFailedDependency, "EMAIL_FAILED", "Email not sent", err.Error())
	case errors.Is(err, service.ErrBusinessConfirm):
		ProblemBadRequest(c, "NAME_MISMATCH", err.Error())
	case errors.Is(err, service.ErrBusinessNameTaken):
		ProblemConflict(c, "NAME_EXISTS", err.Error())
	case errors.Is(err, service.ErrBusinessIsHome), errors.Is(err, service.ErrBusinessIsOn):
		ProblemConflict(c, ProblemCodeConflict, err.Error())
	case errors.Is(err, service.ErrDeviceLimitReached):
		ProblemConflict(c, httpx.CodeDeviceLimitReached, err.Error())
	default:
		ProblemInternal(c, err.Error())
	}
}
