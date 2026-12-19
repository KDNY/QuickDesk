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

const ctxKeyBusiness = "auth.business"

// BusinessKeys is what APIKeyAuth needs to know about businesses.
type BusinessKeys interface {
	ByKey(key string) (models.Business, error)
	Get(id uint) (models.Business, bool)
}

// DynamicSettingsProvider is the interface APIKeyAuth needs to read live settings.
type DynamicSettingsProvider interface {
	GetAllowedOrigins() []string
}

// APIKeyAuth finds the business a request belongs to: from its X-API-Key, or
// the home business for a web page from an allowed origin. Requests with
// neither are always refused.
type APIKeyAuth struct {
	businesses BusinessKeys
	settings   DynamicSettingsProvider
}

func NewAPIKeyAuth(businesses BusinessKeys, settings DynamicSettingsProvider) *APIKeyAuth {
	return &APIKeyAuth{businesses: businesses, settings: settings}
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
		business, err := a.businesses.ByKey(key)
		if errors.Is(err, service.ErrKeyInvalid) && a.validateOrigin(c) {
			if home, ok := a.businesses.Get(models.HomeBusinessID); ok {
				business, err = home, nil
			}
		}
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
