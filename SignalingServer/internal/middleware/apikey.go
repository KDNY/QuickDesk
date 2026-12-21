package middleware

import (
	"errors"
	"net/http"
	"strings"

	"quickdesk/signaling/internal/httpx"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/observability"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
)

const (
	ctxKeyBusiness = "auth.business"
	ctxKeyWeb      = "auth.web"
)

// BusinessKeys is what APIKeyAuth needs to know about businesses.
type BusinessKeys interface {
	ByKey(key string) (models.Business, error)
	OnWeb(id uint) (models.Business, error)
}

// DynamicSettingsProvider is the interface APIKeyAuth needs to read live settings.
type DynamicSettingsProvider interface {
	GetAllowedOrigins() []string
}

// APIKeyAuth finds the business a request belongs to: from its X-API-Key, or
// for the web page (an allowed origin and no key) from the account that is
// signed in. Requests with neither are always refused.
type APIKeyAuth struct {
	businesses BusinessKeys
	settings   DynamicSettingsProvider
	tokens     *service.TokenService
	users      UserBusinessLookup
}

func NewAPIKeyAuth(businesses BusinessKeys, settings DynamicSettingsProvider, tokens *service.TokenService, users UserBusinessLookup) *APIKeyAuth {
	return &APIKeyAuth{businesses: businesses, settings: settings, tokens: tokens, users: users}
}

func (a *APIKeyAuth) validateOrigin(c *gin.Context) bool {
	origins := a.settings.GetAllowedOrigins()
	if len(origins) == 0 {
		return false
	}
	reqOrigin := strings.TrimRight(strings.ToLower(c.GetHeader("Origin")), "/")
	if reqOrigin == "" {
		return false
	}
	for _, o := range origins {
		if strings.TrimRight(strings.ToLower(o), "/") == reqOrigin {
			return true
		}
	}
	return false
}

func (a *APIKeyAuth) Required() gin.HandlerFunc {
	return func(c *gin.Context) {
		key := c.GetHeader("X-API-Key")
		if key == "" {
			key = c.Query("api_key")
		}
		if key == "" && a.validateOrigin(c) {
			a.web(c)
			return
		}
		business, err := a.businesses.ByKey(key)
		if err == nil {
			c.Set(ctxKeyBusiness, business)
			c.Next()
			return
		}

		// The code stays FORBIDDEN, which installed apps already explain; the
		// reason is for apps that can say more.
		reason, detail := "KEY_INVALID", "Invalid or missing API key / origin not allowed"
		switch {
		case errors.Is(err, service.ErrBusinessOff):
			reason, detail = "BUSINESS_OFF", "This business is turned off"
		case errors.Is(err, service.ErrKeyOff):
			reason, detail = "KEY_OFF", "This API key is turned off"
		}
		observability.Event("api_auth", "rejected", map[string]interface{}{
			"origin": c.GetHeader("Origin"), "path": c.Request.URL.Path, "reason": reason, "request_id": c.GetString("request_id"),
		})
		httpx.WriteProblemJSON(c, http.StatusForbidden, httpx.CodeForbidden, "Forbidden", detail, gin.H{"reason": reason})
	}
}

// web lets the web page sign in, and after that use what an account may use.
// Everything else needs a key.
func (a *APIKeyAuth) web(c *gin.Context) {
	c.Set(ctxKeyWeb, true)
	switch path := c.FullPath(); {
	case path == "/v1/auth/sessions", path == "/v1/auth/tokens:refresh":
		// The handlers find the business of the account themselves.
		c.Next()
		return
	case path == "/v1/features", path == "/v1/ice-config",
		path == "/v1/devices/:device_id/access-code:verify",
		path == "/v1/me", strings.HasPrefix(path, "/v1/me/"):
	default:
		a.refuseWeb(c, "KEY_NEEDED")
		httpx.WriteProblemJSON(c, http.StatusForbidden, httpx.CodeForbidden, "Forbidden", "Not available on the web page", gin.H{"reason": "KEY_NEEDED"})
		return
	}

	_, uid, err := a.tokens.LookupAccessToken(c.Request.Context(), service.ScopeUser, bearerOrQuery(c))
	if err != nil {
		a.refuseWeb(c, "NOT_SIGNED_IN")
		httpx.Unauthorized(c, httpx.CodeTokenExpired, "Sign in first")
		return
	}
	id, err := a.users.BusinessOf(c.Request.Context(), uid)
	if err != nil && !errors.Is(err, service.ErrUserNotFound) {
		httpx.Internal(c, "Failed to load the account")
		return
	}
	business, err := a.businesses.OnWeb(id)
	if err != nil {
		WebBusinessProblem(c, err)
		return
	}
	c.Set(ctxKeyBusiness, business)
	c.Next()
}

func (a *APIKeyAuth) refuseWeb(c *gin.Context, reason string) {
	observability.Event("api_auth", "rejected", map[string]interface{}{
		"origin": c.GetHeader("Origin"), "path": c.Request.URL.Path, "reason": reason, "request_id": c.GetString("request_id"),
	})
}

// WebBusinessProblem answers an account whose business may not use the web page.
func WebBusinessProblem(c *gin.Context, err error) {
	reason, detail := "BUSINESS_OFF", "This business is turned off"
	if errors.Is(err, service.ErrWebAccessOff) {
		reason, detail = "WEB_ACCESS_OFF", "Web access is turned off for this business"
	}
	httpx.WriteProblemJSON(c, http.StatusForbidden, httpx.CodeForbidden, "Forbidden", detail, gin.H{"reason": reason})
}

// IsWeb tells whether the request comes from the web page, without a key.
func IsWeb(c *gin.Context) bool {
	return c.GetBool(ctxKeyWeb)
}

// CurrentBusiness returns the business APIKeyAuth.Required() found. Without
// that middleware it is the zero value, which owns nothing.
func CurrentBusiness(c *gin.Context) models.Business {
	if v, ok := c.Get(ctxKeyBusiness); ok {
		if b, ok := v.(models.Business); ok {
			return b
		}
	}
	return models.Business{}
}
