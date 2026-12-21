package handler

import (
	"errors"
	"fmt"
	"log"
	"net/http"

	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/observability"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
)

// DeviceHandler serves the user-scoped device surface under /v1/me/*:
//
//	GET    /v1/me/devices
//	POST   /v1/me/devices                    (bind/takeover)
//	GET    /v1/me/devices/:device_id
//	PATCH  /v1/me/devices/:device_id         (remark / device_name / names)
//	DELETE /v1/me/devices/:device_id         (unbind)
//	DELETE /v1/me/devices/:device_id/session (clear logged_in)
//	GET    /v1/me/connections
//	POST   /v1/me/connections
//	GET    /v1/me/favorites
//	POST   /v1/me/favorites
//	PATCH  /v1/me/favorites/:device_id
//	DELETE /v1/me/favorites/:device_id
//
// All routes require middleware.UserAuth.Required(). Every mutation that
// observers care about publishes an event through EventBus so the realtime
// WS / webhook / audit subscribers stay up to date.
type DeviceHandler struct {
	devices     *service.DeviceService
	favorites   *service.FavoriteService
	connections *service.ConnectionService
	presence    *service.PresenceService
	bus         *service.EventBus
	rateLimit   *service.RateLimitService // bind proof shares the access-code failure limits
}

func NewDeviceHandler(
	devices *service.DeviceService,
	favorites *service.FavoriteService,
	connections *service.ConnectionService,
	presence *service.PresenceService,
	bus *service.EventBus,
	rateLimit *service.RateLimitService,
) *DeviceHandler {
	return &DeviceHandler{
		devices:     devices,
		favorites:   favorites,
		connections: connections,
		presence:    presence,
		bus:         bus,
		rateLimit:   rateLimit,
	}
}

// -----------------------------------------------------------------------
// Envelope helpers
// -----------------------------------------------------------------------

// deviceItem is the per-device wire shape used by GET /v1/me/devices (搂2.2).
// `online` and `logged_in` are derived from PresenceService at response
// time; they are never persisted on the device row.
type deviceItem struct {
	DeviceID       string `json:"device_id"`
	DeviceName     string `json:"device_name"`
	RestaurantName string `json:"restaurant_name"`
	StationName    string `json:"station_name"`
	Remark         string `json:"remark"`
	Online         bool   `json:"online"`
	LoggedIn       bool   `json:"logged_in"`
	AccessCode     string `json:"access_code"`
	OS             string `json:"os"`
	OSVersion      string `json:"os_version"`
	AppVersion     string `json:"app_version"`
	LastSeenAt     string `json:"last_seen_at,omitempty"`
}

func (h *DeviceHandler) toDeviceItem(d *models.Device, own models.UserDevice, online bool) deviceItem {
	restaurant, station := service.DisplayNames(d, own)
	return deviceItem{
		DeviceID:       d.DeviceID,
		DeviceName:     d.DeviceName,
		RestaurantName: restaurant,
		StationName:    station,
		Remark:         own.Remark,
		Online:         online,
		LoggedIn:       d.LoggedIn && online,
		AccessCode:     d.AccessCode,
		OS:             d.OS,
		OSVersion:      d.OSVersion,
		AppVersion:     d.AppVersion,
		LastSeenAt:     service.FormatLastSeen(d.LastSeenAt),
	}
}

// -----------------------------------------------------------------------
// Listing / detail
// -----------------------------------------------------------------------

// ListMine handles GET /v1/me/devices. Cursor pagination is keyed on the
// device's internal id (DESC) 鈥?the caller opaquely round-trips the cursor.
func (h *DeviceHandler) ListMine(c *gin.Context) {
	uid := middleware.MustUserID(c)

	devs, err := h.devices.ListByUser(c.Request.Context(), uid)
	if err != nil {
		ProblemInternal(c, "Failed to list devices")
		return
	}
	supported, err := h.favorites.SupportedDevices(c.Request.Context(), uid)
	if err != nil {
		ProblemInternal(c, "Failed to list devices")
		return
	}
	devs = append(devs, supported...)

	// The account's own records and the presence, one query each.
	ids := make([]string, 0, len(devs))
	for _, d := range devs {
		ids = append(ids, d.DeviceID)
	}
	own := h.devices.Registrations(c.Request.Context(), uid, ids...)
	onlineMap := h.presence.BulkOnline(c.Request.Context(), ids)

	items := make([]deviceItem, 0, len(devs))
	for i := range devs {
		items = append(items, h.toDeviceItem(&devs[i], own[devs[i].DeviceID], onlineMap[devs[i].DeviceID]))
	}

	c.JSON(http.StatusOK, gin.H{"items": items})
}

// GetOne handles GET /v1/me/devices/:device_id.
func (h *DeviceHandler) GetOne(c *gin.Context) {
	uid := middleware.MustUserID(c)
	deviceID := c.Param("device_id")

	d, err := h.devices.GetByDeviceID(c.Request.Context(), deviceID)
	if err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			ProblemNotFound(c, ProblemCodeDeviceNotFound, "Device not found")
			return
		}
		ProblemInternal(c, err.Error())
		return
	}
	if d.UserID == nil || *d.UserID != uid {
		if d = h.supportedDevice(c, uid, deviceID); d == nil {
			ProblemForbidden(c, ProblemCodeForbidden, "Device is not owned by this user")
			return
		}
	}

	own := h.devices.Registrations(c.Request.Context(), uid, deviceID)[deviceID]
	online := h.presence.IsOnline(c.Request.Context(), deviceID)
	c.JSON(http.StatusOK, h.toDeviceItem(d, own, online))
}

// supportedDevice is a customer's device uid saved for support, or nil.
func (h *DeviceHandler) supportedDevice(c *gin.Context, uid uint, deviceID string) *models.Device {
	supported, err := h.favorites.SupportedDevices(c.Request.Context(), uid)
	if err != nil {
		log.Printf("[Device] supported devices lookup failed user=%d: %v", uid, err)
	}
	for i := range supported {
		if supported[i].DeviceID == deviceID {
			return &supported[i]
		}
	}
	return nil
}

// -----------------------------------------------------------------------
// Bind / unbind / clear session
// -----------------------------------------------------------------------

type bindDeviceReq struct {
	DeviceID string `json:"device_id" binding:"required"`
	// AccessCode proves possession: required unless the caller already owns the device.
	AccessCode string `json:"access_code"`
	// KeepOwner refuses with 409 instead of taking the device over from another account.
	KeepOwner bool `json:"keep_owner"`
}

// codeGuessAllowed applies the brute-force limits of access-code:verify and
// answers the request when they are reached.
func (h *DeviceHandler) codeGuessAllowed(c *gin.Context, deviceID string) bool {
	decision, _ := h.rateLimit.CheckVerifyPreflight(c.Request.Context(), deviceID, c.ClientIP())
	if !decision.Blocked {
		return true
	}
	if decision.RetryAfterSec > 0 {
		c.Header("Retry-After", fmt.Sprintf("%d", decision.RetryAfterSec))
	}
	ProblemForbidden(c, ProblemCodeTooManyAttempts, decision.Reason)
	return false
}

func (h *DeviceHandler) writeBindErr(c *gin.Context, deviceID string, err error) {
	switch {
	case errors.Is(err, gorm.ErrRecordNotFound):
		ProblemNotFound(c, ProblemCodeDeviceNotFound, "Device not registered")
	case errors.Is(err, service.ErrBindProofRequired):
		ProblemForbidden(c, ProblemCodeForbidden, err.Error())
	case errors.Is(err, service.ErrBindProofInvalid):
		h.rateLimit.RecordVerifyFailure(c.Request.Context(), deviceID, c.ClientIP())
		ProblemForbidden(c, ProblemCodeInvalidCode, err.Error())
	case errors.Is(err, service.ErrBindHasOwner):
		ProblemConflict(c, ProblemCodeConflict, err.Error())
	default:
		ProblemInternal(c, err.Error())
	}
}

// saveForSupport answers for a device that is not in the account's business: an
// account of the home business gets a customer's device as a favorite and the
// customer stays the owner. Call codeGuessAllowed first.
func (h *DeviceHandler) saveForSupport(c *gin.Context, uid uint, deviceID, accessCode string) {
	saved, err := h.favorites.SaveForSupport(c.Request.Context(), middleware.CurrentBusiness(c).ID, uid, deviceID, accessCode)
	if err != nil {
		h.writeBindErr(c, deviceID, err)
		return
	}
	observability.Event("device", "saved_for_support", map[string]interface{}{
		"device_id":  deviceID,
		"request_id": c.GetString("request_id"),
		"user_id":    uid,
	})
	h.bus.Publish(c.Request.Context(), service.Event{
		Type:     service.EventFavoriteAdded,
		UserID:   uid,
		DeviceID: deviceID,
		Data:     map[string]interface{}{"device_id": deviceID},
	})
	// It is a row of the client list too. Events never carry the code, so the
	// second one makes the apps read it.
	if d := h.supportedDevice(c, uid, deviceID); d != nil {
		own := h.devices.Registrations(c.Request.Context(), uid, deviceID)[deviceID]
		item := h.toDeviceItem(d, own, h.presence.IsOnline(c.Request.Context(), deviceID))
		h.bus.Publish(c.Request.Context(), service.Event{
			Type: service.EventDeviceBound, UserID: uid, DeviceID: deviceID, Data: deviceEventData(item),
		})
		h.announceCode(c, uid, deviceID)
	}
	c.JSON(http.StatusOK, saved)
}

// announceCode makes the account's apps read the code of a device that just
// joined their list; until then they would ask for it at every connection.
func (h *DeviceHandler) announceCode(c *gin.Context, uid uint, deviceID string) {
	h.bus.Publish(c.Request.Context(), service.Event{
		Type: service.EventDeviceAccessCodeChanged, UserID: uid, DeviceID: deviceID,
		Data: map[string]interface{}{"device_id": deviceID, "access_code_changed": true},
	})
}

// deviceEventData is what device.bound / device.added carry: no access code.
func deviceEventData(item deviceItem) map[string]interface{} {
	return map[string]interface{}{
		"device_id":       item.DeviceID,
		"device_name":     item.DeviceName,
		"restaurant_name": item.RestaurantName,
		"station_name":    item.StationName,
		"remark":          item.Remark,
		"online":          item.Online,
		"logged_in":       item.LoggedIn,
		"os":              item.OS,
		"os_version":      item.OSVersion,
		"app_version":     item.AppVersion,
		"last_seen_at":    item.LastSeenAt,
	}
}

// Bind handles POST /v1/me/devices.
func (h *DeviceHandler) Bind(c *gin.Context) {
	uid := middleware.MustUserID(c)
	var req bindDeviceReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	if req.AccessCode != "" && !h.codeGuessAllowed(c, req.DeviceID) {
		return
	}
	result, err := h.devices.BindToUser(c.Request.Context(), middleware.CurrentBusiness(c).ID, req.DeviceID, uid, req.AccessCode, req.KeepOwner)
	if errors.Is(err, gorm.ErrRecordNotFound) {
		h.saveForSupport(c, uid, req.DeviceID, req.AccessCode)
		return
	}
	if err != nil {
		h.writeBindErr(c, req.DeviceID, err)
		return
	}

	online := h.presence.IsOnline(c.Request.Context(), req.DeviceID)
	own := h.devices.Registrations(c.Request.Context(), uid, req.DeviceID)[req.DeviceID]
	item := h.toDeviceItem(result.Device, own, online)
	eventData := deviceEventData(item)

	// Event fan-out. Takeover → (ownership.lost to old owner) + (added to new).
	// Plain bind → device.bound to new owner. The new-owner event carries
	// the non-secret DeviceItem fields so clients can converge via ordered
	// WS patches without issuing a racing HTTP list fetch.
	if result.PreviousOwner != nil {
		observability.Event("device", "ownership_transferred", map[string]interface{}{
			"device_id":     req.DeviceID,
			"new_user_id":   uid,
			"previous_user": *result.PreviousOwner,
			"request_id":    c.GetString("request_id"),
		})
		h.bus.Publish(c.Request.Context(), service.Event{
			Type:     service.EventDeviceOwnershipLost,
			UserID:   *result.PreviousOwner,
			DeviceID: req.DeviceID,
			Data: map[string]interface{}{
				"device_id": req.DeviceID,
				"new_owner": uid,
			},
		})
		if !result.AlreadyOwned {
			h.bus.Publish(c.Request.Context(), service.Event{
				Type:     service.EventDeviceAdded,
				UserID:   uid,
				DeviceID: req.DeviceID,
				Data:     eventData,
			})
		}
	} else if result.AlreadyOwned {
		h.bus.Publish(c.Request.Context(), service.Event{
			Type:     service.EventDeviceSessionUpdated,
			UserID:   uid,
			DeviceID: req.DeviceID,
			Data: map[string]interface{}{
				"device_id": req.DeviceID,
				"online":    item.Online,
				"logged_in": item.LoggedIn,
			},
		})
	} else {
		observability.Event("device", "bound", map[string]interface{}{
			"device_id":  req.DeviceID,
			"request_id": c.GetString("request_id"),
			"user_id":    uid,
		})
		h.bus.Publish(c.Request.Context(), service.Event{
			Type:     service.EventDeviceBound,
			UserID:   uid,
			DeviceID: req.DeviceID,
			Data:     eventData,
		})
	}
	if !result.AlreadyOwned {
		h.announceCode(c, uid, req.DeviceID)
	}

	c.JSON(http.StatusOK, item)
}

// Unbind handles DELETE /v1/me/devices/:device_id.
func (h *DeviceHandler) Unbind(c *gin.Context) {
	uid := middleware.MustUserID(c)
	deviceID := c.Param("device_id")
	favoriteRemoved, err := h.devices.UnbindFromUser(c.Request.Context(), deviceID, uid)
	if err != nil {
		h.writeDeviceErr(c, err)
		return
	}
	if favoriteRemoved {
		h.bus.Publish(c.Request.Context(), service.Event{
			Type:     service.EventFavoriteRemoved,
			UserID:   uid,
			DeviceID: deviceID,
			Data:     map[string]interface{}{"device_id": deviceID},
		})
	}
	h.bus.Publish(c.Request.Context(), service.Event{
		Type:     service.EventDeviceUnbound,
		UserID:   uid,
		DeviceID: deviceID,
		Data:     map[string]interface{}{"device_id": deviceID},
	})
	observability.Event("device", "unbound", map[string]interface{}{
		"device_id":  deviceID,
		"request_id": c.GetString("request_id"),
		"user_id":    uid,
	})
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

// ClearSession handles DELETE /v1/me/devices/:device_id/session.
func (h *DeviceHandler) ClearSession(c *gin.Context) {
	uid := middleware.MustUserID(c)
	deviceID := c.Param("device_id")
	if err := h.devices.ClearSession(c.Request.Context(), deviceID, uid); err != nil {
		h.writeDeviceErr(c, err)
		return
	}
	h.bus.Publish(c.Request.Context(), service.Event{
		Type:     service.EventDeviceSessionUpdated,
		UserID:   uid,
		DeviceID: deviceID,
		Data: map[string]interface{}{
			"device_id": deviceID,
			"logged_in": false,
		},
	})
	observability.Event("device", "session_cleared", map[string]interface{}{
		"device_id":  deviceID,
		"request_id": c.GetString("request_id"),
		"user_id":    uid,
	})
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

// -----------------------------------------------------------------------
// PATCH metadata
// -----------------------------------------------------------------------

type patchDeviceReq struct {
	DeviceName *string `json:"device_name"`
	Remark     *string `json:"remark"`
	// The account's own names; '' goes back to what the device reports. These
	// two also work for a favorite that is not registered to the account.
	RestaurantName *string `json:"restaurant_name"`
	StationName    *string `json:"station_name"`
}

func (h *DeviceHandler) Patch(c *gin.Context) {
	uid := middleware.MustUserID(c)
	deviceID := c.Param("device_id")
	var req patchDeviceReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	rename := req.RestaurantName != nil || req.StationName != nil
	if req.DeviceName == nil && req.Remark == nil && !rename {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "no patchable fields supplied")
		return
	}
	if rename {
		h.rename(c, uid, deviceID, req)
		return
	}
	if err := h.devices.PatchMeta(c.Request.Context(), deviceID, uid, service.PatchMetaInput{
		DeviceName: req.DeviceName,
		Remark:     req.Remark,
	}); err != nil {
		h.writeDeviceErr(c, err)
		return
	}
	if req.DeviceName != nil {
		h.bus.Publish(c.Request.Context(), service.Event{
			Type:     service.EventDeviceNameChanged,
			UserID:   uid,
			DeviceID: deviceID,
			Data: map[string]interface{}{
				"device_id":   deviceID,
				"device_name": *req.DeviceName,
			},
		})
	}
	if req.Remark != nil {
		h.bus.Publish(c.Request.Context(), service.Event{
			Type:     service.EventDeviceRemarkChanged,
			UserID:   uid,
			DeviceID: deviceID,
			Data: map[string]interface{}{
				"device_id": deviceID,
				"remark":    *req.Remark,
			},
		})
	}
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}

// rename stores the account's own names and tells its other screens.
func (h *DeviceHandler) rename(c *gin.Context, uid uint, deviceID string, req patchDeviceReq) {
	if req.DeviceName != nil || req.Remark != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, "send the names separately from remark / device_name")
		return
	}
	restaurant, station, registered, err := h.devices.Rename(c.Request.Context(), deviceID, uid, service.RenameInput{
		RestaurantName: req.RestaurantName,
		StationName:    req.StationName,
	})
	if err != nil {
		h.writeDeviceErr(c, err)
		return
	}
	names := map[string]interface{}{
		"device_id":       deviceID,
		"restaurant_name": restaurant,
		"station_name":    station,
	}
	eventType := service.EventDeviceInfoChanged
	if !registered {
		eventType = service.EventFavoriteUpdated
	}
	h.bus.Publish(c.Request.Context(), service.Event{Type: eventType, UserID: uid, DeviceID: deviceID, Data: names})
	c.JSON(http.StatusOK, names)
}

// writeDeviceErr maps DeviceService sentinel errors to RFC7807.
func (h *DeviceHandler) writeDeviceErr(c *gin.Context, err error) {
	switch {
	case errors.Is(err, gorm.ErrRecordNotFound):
		ProblemNotFound(c, ProblemCodeDeviceNotFound, "Device not found")
	case errors.Is(err, service.ErrDeviceNotOwned):
		ProblemForbidden(c, ProblemCodeForbidden, "Device is not owned by this user")
	default:
		ProblemInternal(c, err.Error())
	}
}

// -----------------------------------------------------------------------
// Connections
// -----------------------------------------------------------------------

type recordConnectionReq struct {
	DeviceID   string `json:"device_id" binding:"required"`
	DeviceName string `json:"device_name"`
	Duration   int    `json:"duration"`
	Status     string `json:"status" binding:"required"`
	ErrorMsg   string `json:"error_msg"`
}

func (h *DeviceHandler) RecordConnection(c *gin.Context) {
	uid := middleware.MustUserID(c)
	var req recordConnectionReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	row, err := h.connections.Record(c.Request.Context(), uid, service.RecordInput{
		DeviceID:   req.DeviceID,
		DeviceName: req.DeviceName,
		ConnectIP:  c.ClientIP(),
		Duration:   req.Duration,
		Status:     req.Status,
		ErrorMsg:   req.ErrorMsg,
	})
	if err != nil {
		if errors.Is(err, service.ErrInvalidConnectionStatus) {
			ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
			return
		}
		ProblemInternal(c, err.Error())
		return
	}
	c.JSON(http.StatusOK, row)
}

func (h *DeviceHandler) ListConnections(c *gin.Context) {
	uid := middleware.MustUserID(c)
	p := ParseCursor(c)
	cur, err := DecodeCursor(p.Cursor)
	if err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	params := service.ConnectionListParams{Limit: p.Limit + 1}
	if cur.OffsetAt != "" {
		if t, perr := parseTime(cur.OffsetAt); perr == nil {
			params.Before = t
		}
	}
	rows, err := h.connections.List(c.Request.Context(), uid, params)
	if err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	var next string
	if len(rows) > p.Limit {
		last := rows[p.Limit-1]
		next = EncodeCursor(CursorPayload{OffsetAt: last.CreatedAt.UTC().Format("2006-01-02T15:04:05.000Z")})
		rows = rows[:p.Limit]
	}
	c.JSON(http.StatusOK, gin.H{"items": rows, "next_cursor": next})
}

// -----------------------------------------------------------------------
// Favorites
// -----------------------------------------------------------------------

type addFavoriteReq struct {
	DeviceID       string `json:"device_id" binding:"required"`
	DeviceName     string `json:"device_name"`
	AccessPassword string `json:"access_password" binding:"max=32"`
}

type patchFavoriteReq struct {
	DeviceName     *string `json:"device_name"`
	AccessPassword *string `json:"access_password" binding:"omitempty,max=32"`
}

func (h *DeviceHandler) ListFavorites(c *gin.Context) {
	uid := middleware.MustUserID(c)
	items, err := h.favorites.List(c.Request.Context(), uid)
	if err != nil {
		ProblemInternal(c, err.Error())
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": items})
}

func (h *DeviceHandler) AddFavorite(c *gin.Context) {
	uid := middleware.MustUserID(c)
	var req addFavoriteReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	fav, err := h.favorites.Add(c.Request.Context(), middleware.CurrentBusiness(c).ID, uid, service.FavoriteInput{
		DeviceID:       req.DeviceID,
		DeviceName:     req.DeviceName,
		AccessPassword: req.AccessPassword,
	})
	if err != nil {
		if errors.Is(err, service.ErrFavoriteExists) {
			ProblemConflict(c, ProblemCodeConflict, err.Error())
			return
		}
		if errors.Is(err, gorm.ErrRecordNotFound) {
			if h.codeGuessAllowed(c, req.DeviceID) {
				h.saveForSupport(c, uid, req.DeviceID, req.AccessPassword)
			}
			return
		}
		ProblemInternal(c, err.Error())
		return
	}
	h.bus.Publish(c.Request.Context(), service.Event{
		Type:     service.EventFavoriteAdded,
		UserID:   uid,
		DeviceID: req.DeviceID,
		Data: map[string]interface{}{
			"device_id":   req.DeviceID,
			"device_name": req.DeviceName,
		},
	})
	c.JSON(http.StatusOK, fav)
}

func (h *DeviceHandler) UpdateFavorite(c *gin.Context) {
	uid := middleware.MustUserID(c)
	deviceID := c.Param("device_id")
	var req patchFavoriteReq
	if err := c.ShouldBindJSON(&req); err != nil {
		ProblemBadRequest(c, ProblemCodeInvalidRequest, err.Error())
		return
	}
	fav, err := h.favorites.Update(c.Request.Context(), uid, deviceID, service.FavoritePatch{
		DeviceName:     req.DeviceName,
		AccessPassword: req.AccessPassword,
	})
	if err != nil {
		if errors.Is(err, service.ErrFavoriteNotFound) {
			ProblemNotFound(c, ProblemCodeNotFound, err.Error())
			return
		}
		ProblemInternal(c, err.Error())
		return
	}
	h.bus.Publish(c.Request.Context(), service.Event{
		Type:     service.EventFavoriteUpdated,
		UserID:   uid,
		DeviceID: deviceID,
		Data: map[string]interface{}{
			"device_id": deviceID,
		},
	})
	c.JSON(http.StatusOK, fav)
}

func (h *DeviceHandler) DeleteFavorite(c *gin.Context) {
	uid := middleware.MustUserID(c)
	deviceID := c.Param("device_id")
	supported := h.supportedDevice(c, uid, deviceID) != nil
	if err := h.favorites.Delete(c.Request.Context(), uid, deviceID); err != nil {
		if errors.Is(err, service.ErrFavoriteNotFound) {
			ProblemNotFound(c, ProblemCodeNotFound, err.Error())
			return
		}
		ProblemInternal(c, err.Error())
		return
	}
	h.bus.Publish(c.Request.Context(), service.Event{
		Type:     service.EventFavoriteRemoved,
		UserID:   uid,
		DeviceID: deviceID,
		Data:     map[string]interface{}{"device_id": deviceID},
	})
	if supported { // it was in the client list only because of the favorite
		h.bus.Publish(c.Request.Context(), service.Event{
			Type:     service.EventDeviceUnbound,
			UserID:   uid,
			DeviceID: deviceID,
			Data:     map[string]interface{}{"device_id": deviceID},
		})
	}
	c.JSON(http.StatusOK, gin.H{"status": "ok"})
}
