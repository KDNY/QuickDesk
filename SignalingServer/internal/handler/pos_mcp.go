package handler

import (
	"context"
	"errors"
	"log"
	"net/http"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
	"github.com/modelcontextprotocol/go-sdk/auth"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// PosMCPHandler is the MCP server for AI agents of others: Claude Code, Codex
// and the like. What the tools do is in service.PosAgentTools. See
// docs/pos-mcp.md.
type PosMCPHandler struct {
	keys *service.PosAgentKeyService
	http http.Handler
}

func NewPosMCPHandler(keys *service.PosAgentKeyService, version string) *PosMCPHandler {
	if version == "" {
		version = "dev"
	}
	h := &PosMCPHandler{keys: keys}
	server := mcp.NewServer(&mcp.Implementation{Name: "dialpos", Title: "DialPOS", Version: version}, &mcp.ServerOptions{Instructions: service.PosAgentRules})
	closed := false // it only works with the POS, and "not destructive" below
	for _, t := range service.PosAgentTools {
		hints := &mcp.ToolAnnotations{Title: t.Title, ReadOnlyHint: t.ReadOnly, OpenWorldHint: &closed}
		if t.Harmless {
			hints.IdempotentHint, hints.DestructiveHint = true, &closed
		}
		server.AddTool(&mcp.Tool{
			Name: t.Name, Title: t.Title, Description: t.Description, InputSchema: t.Schema,
			Annotations: hints,
		}, h.tool(t.Name))
	}

	streamable := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, &mcp.StreamableHTTPOptions{
		Stateless: true, JSONResponse: true, MaxRequestBodyBytes: 256 * 1024, PropagateRequestCancellation: true,
		// That check is for servers without a sign-in. This one sits behind a proxy
		// on the same machine, which it would refuse.
		DisableLocalhostProtection: true,
	})
	h.http = http.NewCrossOriginProtection().Handler(auth.RequireBearerToken(h.verify, nil)(streamable))
	return h
}

type posMCPIP struct{}

func (h *PosMCPHandler) Handle(c *gin.Context) {
	h.http.ServeHTTP(c.Writer, c.Request.WithContext(context.WithValue(c.Request.Context(), posMCPIP{}, c.ClientIP())))
}

func (h *PosMCPHandler) verify(ctx context.Context, token string, _ *http.Request) (*auth.TokenInfo, error) {
	k, err := h.keys.Check(ctx, token)
	if errors.Is(err, service.ErrPosKeyInvalid) {
		return nil, auth.ErrInvalidToken
	}
	if err != nil {
		log.Printf("[pos-mcp] key lookup failed: %v", err)
		return nil, errors.New("the key could not be checked")
	}
	ip, _ := ctx.Value(posMCPIP{}).(string)
	return &auth.TokenInfo{Expiration: k.ExpiresAt, Extra: map[string]any{"key": k, "ip": ip}}, nil
}

func (h *PosMCPHandler) tool(name string) mcp.ToolHandler {
	return func(ctx context.Context, req *mcp.CallToolRequest) (*mcp.CallToolResult, error) {
		if req.Extra == nil || req.Extra.TokenInfo == nil {
			return nil, errors.New("not signed in")
		}
		k, ok := req.Extra.TokenInfo.Extra["key"].(*models.PosAgentKey)
		if !ok {
			return nil, errors.New("not signed in")
		}
		ip, _ := req.Extra.TokenInfo.Extra["ip"].(string)
		row, failed, err := h.keys.Use(ctx, k, name, req.Params.Arguments, service.PosCommandBy{AdminID: k.AdminID, Name: k.AdminName, IP: ip})
		text := ""
		if err != nil { // the agent can read it, so not an error of the protocol
			text, failed = service.PosAgentError(err), true
		} else {
			text = service.PosAgentAnswer(row, service.PosAgentMaxResult)
		}
		return &mcp.CallToolResult{IsError: failed, Content: []mcp.Content{&mcp.TextContent{Text: text}}}, nil
	}
}
