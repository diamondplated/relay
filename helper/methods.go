package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-gmessages/pkg/libgm"
	"go.mau.fi/mautrix-gmessages/pkg/libgm/gmproto"
	"go.mau.fi/mautrix-gmessages/pkg/libgm/util"
	"go.mau.fi/util/ptr"
	"go.mau.fi/util/variationselector"
)

type handlerFunc func(c *Core, params json.RawMessage) (any, error)

var methods map[string]handlerFunc

func init() {
	methods = map[string]handlerFunc{
		"start":               methodStart,
		"pair.google":         methodPairGoogle,
		"pair.qr":             methodPairQR,
		"pair.cancel":         methodPairCancel,
		"cookies.update":      methodCookiesUpdate,
		"unpair":              methodUnpair,
		"conversations.list":  methodConversationsList,
		"conversation.get":    methodConversationGet,
		"conversation.update": methodConversationUpdate,
		"conversation.start":  methodConversationStart,
		"messages.list":       methodMessagesList,
		"message.send":        methodMessageSend,
		"message.react":       methodMessageReact,
		"message.delete":      methodMessageDelete,
		"message.markRead":    methodMessageMarkRead,
		"typing.set":          methodTypingSet,
		"media.download":      methodMediaDownload,
		"media.fullSize":      methodMediaFullSize,
		"avatars.get":         methodAvatarsGet,
		"contacts.list":       methodContactsList,
		"contacts.top":        methodContactsTop,
		"session.takeover":    methodSessionTakeover,
		"status":              methodStatus,
	}
}

const (
	maxAttachmentBytes = 100 << 20
	maxAttachments     = 10
	maxTextBytes       = 64 << 10
	maxIDLen           = 512
	phoneTimeout       = 2 * time.Minute
	uploadTimeout      = 10 * time.Minute
)

// decodeParams unmarshals params into dst; any shape error is bad_request.
func decodeParams(params json.RawMessage, dst any) error {
	if err := json.Unmarshal(params, dst); err != nil {
		return errBadRequest("invalid params: " + jsonErrorText(err))
	}
	return nil
}

func jsonErrorText(err error) string {
	var typeErr *json.UnmarshalTypeError
	if errors.As(err, &typeErr) {
		return "field " + typeErr.Field + " has the wrong type"
	}
	return "not a JSON object of the expected shape"
}

func requireID(name, v string) error {
	if strings.TrimSpace(v) == "" {
		return errBadRequest(name + " is required")
	}
	if len(v) > maxIDLen {
		return errBadRequest(name + " is too long")
	}
	return nil
}

func clampCount(v *int, def, max int) (int64, error) {
	if v == nil {
		return int64(def), nil
	}
	if *v < 1 || *v > max {
		return 0, errBadRequest("count out of range")
	}
	return int64(*v), nil
}

// ---- start / session ----

type startParams struct {
	Session *string `json:"session"`
	Debug   bool    `json:"debug"`
}

func methodStart(c *Core, params json.RawMessage) (any, error) {
	var p startParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	c.logs.setDebug(p.Debug)
	var auth *libgm.AuthData
	if p.Session != nil && *p.Session != "" {
		var err error
		if auth, err = decodeSession(*p.Session); err != nil {
			return nil, err
		}
	}
	c.mu.Lock()
	c.dropClientLocked()
	if auth == nil || auth.Browser == nil || auth.TachyonAuthToken == nil {
		// No session, or one that never finished pairing: wait for pair.google.
		c.auth = nil
		c.mu.Unlock()
		c.cache.reset()
		return map[string]string{"state": "unpaired"}, nil
	}
	c.auth = auth
	cli, gen := c.installClientLocked()
	c.mu.Unlock()
	c.cache.reset()
	c.sessMu.Lock()
	c.lastSession = *p.Session
	c.sessMu.Unlock()
	if auth.IsGoogleAccount() && !auth.HasCookies() {
		// Paired, but the Google cookies were dropped earlier: the app must sign in again.
		go c.authExpired(gen)
	} else {
		go c.connect(cli, gen)
	}
	return map[string]string{"state": "connecting"}, nil
}

func methodCookiesUpdate(c *Core, params json.RawMessage) (any, error) {
	cookies, err := parseCookies(params)
	if err != nil {
		return nil, err
	}
	c.mu.Lock()
	auth := c.auth
	if auth == nil || auth.Browser == nil {
		c.mu.Unlock()
		return nil, newErr(codeNotPaired, "not paired with a phone")
	}
	if !auth.IsGoogleAccount() {
		// A QR pairing never holds Google cookies; don't let one start.
		c.mu.Unlock()
		return nil, errBadRequest("this pairing was made with a QR code and has no Google sign-in")
	}
	auth.SetCookies(cookies)
	cli, gen := c.installClientLocked()
	c.mu.Unlock()

	// As the bridge's re-auth does: make sure the new cookies are for the same account.
	ctx, cancel := c.reqCtx(60 * time.Second)
	defer cancel()
	if err := cli.FetchConfig(ctx); err != nil {
		go c.connect(cli, gen)
		return nil, err
	}
	email := strings.ToLower(cli.Config.GetDeviceInfo().GetEmail())
	if email == "" {
		go c.authExpired(gen)
		return nil, newErr(codeAuthExpired, "Google did not accept these cookies")
	}
	if paired := strings.ToLower(auth.Mobile.GetSourceID()); paired != "" && paired != email {
		go c.authExpired(gen)
		return nil, newErr(codeAuthExpired, "signed in with a different Google account than the paired one")
	}
	c.emitSession(false)
	go c.connect(cli, gen)
	return struct{}{}, nil
}

func methodUnpair(c *Core, _ json.RawMessage) (any, error) {
	c.mu.Lock()
	cli := c.cli
	hadAuth := c.auth != nil
	c.mu.Unlock()
	if cli != nil {
		ctx, cancel := c.reqCtx(15 * time.Second)
		if err := cli.Unpair(ctx); err != nil {
			c.log.Warn().Err(err).Msg("unpair request failed, forgetting the session anyway")
		}
		cancel()
	}
	c.mu.Lock()
	c.dropClientLocked()
	c.auth = nil
	c.mu.Unlock()
	c.cache.reset()
	if cli != nil || hadAuth {
		c.emitConnection("disconnected", nil)
	}
	c.emitSessionNull()
	return struct{}{}, nil
}

func methodStatus(c *Core, _ json.RawMessage) (any, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	paired := c.auth != nil && c.auth.Browser != nil
	connected := c.cli != nil && c.connected && c.cli.IsConnected()
	return map[string]bool{
		"paired":          paired,
		"connected":       connected,
		"phoneResponding": paired && c.phoneOK,
	}, nil
}

func methodSessionTakeover(c *Core, _ json.RawMessage) (any, error) {
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()
	return struct{}{}, cli.SetActiveSession(ctx)
}

// ---- conversations ----

var folders = map[string]gmproto.ListConversationsRequest_Folder{
	"inbox":        gmproto.ListConversationsRequest_INBOX,
	"archive":      gmproto.ListConversationsRequest_ARCHIVE,
	"spam_blocked": gmproto.ListConversationsRequest_SPAM_BLOCKED,
}

type conversationsListParams struct {
	Folder string  `json:"folder"`
	Count  *int    `json:"count"`
	Cursor *string `json:"cursor"`
}

func methodConversationsList(c *Core, params json.RawMessage) (any, error) {
	var p conversationsListParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if p.Folder == "" {
		p.Folder = "inbox"
	}
	folder, ok := folders[p.Folder]
	if !ok {
		return nil, errBadRequest("folder must be inbox, archive or spam_blocked")
	}
	count, err := clampCount(p.Count, 75, 500)
	if err != nil {
		return nil, err
	}
	cursor, err := decodeCursor(p.Cursor)
	if err != nil {
		return nil, err
	}
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()
	resp, err := cli.ListConversations(ctx, &gmproto.ListConversationsRequest{Count: count, Folder: folder, Cursor: cursor})
	if err != nil {
		return nil, err
	}
	convs := make([]Conversation, 0, len(resp.GetConversations()))
	for _, conv := range resp.GetConversations() {
		c.cache.putConversation(conv)
		convs = append(convs, c.convertConversation(conv))
	}
	return map[string]any{"conversations": convs, "cursor": encodeCursor(resp.GetCursor())}, nil
}

type conversationIDParams struct {
	ConversationID string `json:"conversationID"`
}

// getConversation returns the conversation from the phone (refreshing the cache).
func (c *Core) getConversation(ctx context.Context, cli *libgm.Client, id string) (*gmproto.Conversation, error) {
	conv, err := cli.GetConversation(ctx, id)
	if err != nil {
		return nil, err
	}
	if conv == nil || conv.GetConversationID() == "" {
		return nil, newErr(codeNotFound, "conversation not found")
	}
	c.cache.putConversation(conv)
	return conv, nil
}

// conversationFor prefers the cache and asks the phone on a miss.
func (c *Core) conversationFor(ctx context.Context, cli *libgm.Client, id string) (*gmproto.Conversation, error) {
	if conv := c.cache.conversation(id); conv != nil {
		return conv, nil
	}
	return c.getConversation(ctx, cli, id)
}

func methodConversationGet(c *Core, params json.RawMessage) (any, error) {
	var p conversationIDParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if err := requireID("conversationID", p.ConversationID); err != nil {
		return nil, err
	}
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()
	conv, err := c.getConversation(ctx, cli, p.ConversationID)
	if err != nil {
		return nil, err
	}
	return map[string]any{"conversation": c.convertConversation(conv)}, nil
}

type conversationUpdateParams struct {
	ConversationID string  `json:"conversationID"`
	Action         string  `json:"action"`
	Name           *string `json:"name"`
}

// dmPhone is the other person's number in a one-to-one conversation (needed by delete/block).
func dmPhone(conv *gmproto.Conversation) string {
	if conv.GetIsGroupChat() {
		return ""
	}
	for _, p := range conv.GetParticipants() {
		if p.GetIsVisible() && !p.GetIsMe() && p.GetID().GetNumber() != "" {
			return p.GetID().GetNumber()
		}
	}
	return ""
}

var errPhoneRejected = newErr(codeInternal, "Google Messages on the phone rejected the request")

func methodConversationUpdate(c *Core, params json.RawMessage) (any, error) {
	var p conversationUpdateParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if err := requireID("conversationID", p.ConversationID); err != nil {
		return nil, err
	}
	convID := p.ConversationID
	req := &gmproto.UpdateConversationRequest{ConversationID: convID}
	deleteData := func(phone string) *gmproto.UpdateConversationRequest_DeleteData {
		return &gmproto.UpdateConversationRequest_DeleteData{DeleteData: &gmproto.DeleteConversationData{
			ConversationID: convID,
			Phone:          ptr.NonZero(phone),
		}}
	}
	setStatus := func(status gmproto.ConversationStatus) {
		req.Data = &gmproto.UpdateConversationRequest_UpdateData{UpdateData: &gmproto.UpdateConversationData{
			ConversationID: convID,
			Data:           &gmproto.UpdateConversationData_Status{Status: status},
		}}
	}
	switch p.Action {
	case "archive", "unarchive", "delete", "mute", "unmute", "block", "unblock", "spam":
	case "rename":
		if p.Name == nil || strings.TrimSpace(*p.Name) == "" {
			return nil, errBadRequest("name is required for rename")
		}
		if len(*p.Name) > 1024 {
			return nil, errBadRequest("name is too long")
		}
	default:
		return nil, errBadRequest("unknown action")
	}
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()

	switch p.Action {
	case "archive":
		setStatus(gmproto.ConversationStatus_ARCHIVED)
	case "unarchive":
		setStatus(gmproto.ConversationStatus_ACTIVE)
	case "mute":
		req.Action = gmproto.ConversationActionStatus_MUTE_CONVERSATION
		req.Data = deleteData("")
	case "unmute":
		req.Action = gmproto.ConversationActionStatus_UNMUTE_CONVERSATION
		req.Data = deleteData("")
	case "delete":
		conv, err := c.getConversation(ctx, cli, convID)
		if err != nil {
			var re *rpcError
			if errors.As(err, &re) && re.Code == codeNotFound {
				return struct{}{}, nil // already gone on the phone
			}
			return nil, err
		}
		if conv.GetStatus() == gmproto.ConversationStatus_DELETED {
			return struct{}{}, nil
		}
		return struct{}{}, cli.DeleteConversation(ctx, convID, dmPhone(conv))
	case "block", "spam", "unblock":
		conv, err := c.getConversation(ctx, cli, convID)
		if err != nil {
			return nil, err
		}
		switch p.Action {
		case "block":
			req.Action = gmproto.ConversationActionStatus_BLOCK
			req.Action5 = &gmproto.ConversationAction5{Field2: true}
		case "spam":
			req.Action = gmproto.ConversationActionStatus_BLOCK_AND_REPORT
			req.Action5 = &gmproto.ConversationAction5{Field2: true}
		default:
			req.Action = gmproto.ConversationActionStatus_UNBLOCK
		}
		req.Data = deleteData(dmPhone(conv))
	case "rename":
		conv, err := c.conversationFor(ctx, cli, convID)
		if err != nil {
			return nil, err
		}
		if !conv.GetIsGroupChat() || conv.GetType() != gmproto.ConversationType_RCS {
			return nil, errBadRequest("only RCS group chats can be renamed")
		}
		req.Action = gmproto.ConversationActionStatus_RENAME_GROUP
		req.Data = &gmproto.UpdateConversationRequest_RenameData{RenameData: &gmproto.RenameGroupData{Name: *p.Name}}
	}
	resp, err := cli.UpdateConversation(ctx, req)
	if err != nil {
		return nil, err
	}
	if !resp.GetSuccess() {
		return nil, errPhoneRejected
	}
	return struct{}{}, nil
}

type conversationStartParams struct {
	Numbers   []string `json:"numbers"`
	GroupName *string  `json:"groupName"`
	RCSGroup  bool     `json:"rcsGroup"`
}

func methodConversationStart(c *Core, params json.RawMessage) (any, error) {
	var p conversationStartParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if len(p.Numbers) == 0 || len(p.Numbers) > 100 {
		return nil, errBadRequest("numbers must have 1 to 100 entries")
	}
	req := &gmproto.GetOrCreateConversationRequest{}
	for _, n := range p.Numbers {
		n = strings.TrimSpace(n)
		if n == "" || len(n) > 64 {
			return nil, errBadRequest("numbers must be non-empty phone numbers")
		}
		req.Numbers = append(req.Numbers, &gmproto.ContactNumber{MysteriousInt: 2, Number: n, Number2: n})
	}
	isGroup := len(req.Numbers) > 1
	if isGroup && p.GroupName != nil {
		req.RCSGroupName = ptr.NonZero(strings.TrimSpace(*p.GroupName))
	}
	if isGroup && p.RCSGroup {
		req.RCSGroupName = ptr.Ptr(ptr.Val(req.RCSGroupName))
		req.CreateRCSGroup = ptr.Ptr(true)
	}
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()
	resp, err := cli.GetOrCreateConversation(ctx, req)
	if err == nil && isGroup && resp.GetStatus() == gmproto.GetOrCreateConversationResponse_CREATE_RCS && req.CreateRCSGroup == nil {
		// The phone wants an RCS group for these people: ask again, as the bridge does.
		req.RCSGroupName = ptr.Ptr(ptr.Val(req.RCSGroupName))
		req.CreateRCSGroup = ptr.Ptr(true)
		resp, err = cli.GetOrCreateConversation(ctx, req)
	}
	if err != nil {
		return nil, err
	}
	conv := resp.GetConversation()
	if conv.GetConversationID() == "" {
		return nil, newErr(codeInternal, "the phone did not return a conversation")
	}
	c.cache.putConversation(conv)
	return map[string]any{"conversation": c.convertConversation(conv)}, nil
}

// ---- messages ----

type messagesListParams struct {
	ConversationID string  `json:"conversationID"`
	Count          *int    `json:"count"`
	Cursor         *string `json:"cursor"`
}

func methodMessagesList(c *Core, params json.RawMessage) (any, error) {
	var p messagesListParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if err := requireID("conversationID", p.ConversationID); err != nil {
		return nil, err
	}
	count, err := clampCount(p.Count, 40, 200)
	if err != nil {
		return nil, err
	}
	cursor, err := decodeCursor(p.Cursor)
	if err != nil {
		return nil, err
	}
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()
	resp, err := cli.FetchMessages(ctx, p.ConversationID, count, cursor)
	if err != nil {
		return nil, err
	}
	raw := resp.GetMessages()
	msgs := make([]Message, 0, len(raw))
	// The phone answers newest first; the protocol wants newest last.
	for i := len(raw) - 1; i >= 0; i-- {
		msgs = append(msgs, c.convertMessage(raw[i]))
	}
	return map[string]any{"messages": msgs, "cursor": encodeCursor(resp.GetCursor())}, nil
}

type attachmentParam struct {
	Data string `json:"data"`
	Mime string `json:"mime"`
	Name string `json:"name"`
}

type messageSendParams struct {
	ConversationID string            `json:"conversationID"`
	TmpID          string            `json:"tmpID"`
	Text           string            `json:"text"`
	ReplyToID      *string           `json:"replyToID"`
	Attachments    []attachmentParam `json:"attachments"`
	ForceSMS       bool              `json:"forceSMS"`
}

type decodedAttachment struct {
	data []byte
	mime string
	name string
}

var sendRetryBackoff = []time.Duration{3 * time.Second, 8 * time.Second, 20 * time.Second}

func isTransientSendFailure(s gmproto.SendMessageResponse_Status) bool {
	return s == gmproto.SendMessageResponse_FAILURE_2 || s == gmproto.SendMessageResponse_FAILURE_3
}

func methodMessageSend(c *Core, params json.RawMessage) (any, error) {
	var p messageSendParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if err := requireID("conversationID", p.ConversationID); err != nil {
		return nil, err
	}
	if len(p.TmpID) > maxIDLen {
		return nil, errBadRequest("tmpID is too long")
	}
	if p.TmpID == "" {
		p.TmpID = util.GenerateTmpID()
	}
	if len(p.Text) > maxTextBytes {
		return nil, errBadRequest("text is too long")
	}
	if strings.TrimSpace(p.Text) == "" && len(p.Attachments) == 0 {
		return nil, errBadRequest("text or attachments is required")
	}
	if len(p.Attachments) > maxAttachments {
		return nil, errBadRequest("too many attachments")
	}
	if p.ReplyToID != nil && len(*p.ReplyToID) > maxIDLen {
		return nil, errBadRequest("replyToID is too long")
	}
	attachments := make([]decodedAttachment, 0, len(p.Attachments))
	for _, a := range p.Attachments {
		if a.Data == "" {
			return nil, errBadRequest("attachment data is required")
		}
		if base64.StdEncoding.DecodedLen(len(a.Data)) > maxAttachmentBytes+3 {
			return nil, errBadRequest("attachment is larger than 100 MB")
		}
		data, err := base64.StdEncoding.DecodeString(a.Data)
		if err != nil {
			return nil, errBadRequest("attachment data is not valid base64")
		}
		if len(data) == 0 || len(data) > maxAttachmentBytes {
			return nil, errBadRequest("attachment must be 1 byte to 100 MB")
		}
		mime := strings.TrimSpace(a.Mime)
		if mime == "" || !strings.Contains(mime, "/") {
			mime = http.DetectContentType(data)
		}
		mime, _, _ = strings.Cut(mime, ";")
		name := a.Name
		if name == "" || len(name) > 255 {
			name = "attachment"
		}
		attachments = append(attachments, decodedAttachment{data: data, mime: mime, name: name})
	}

	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(uploadTimeout)
	defer cancel()
	conv, err := c.conversationFor(ctx, cli, p.ConversationID)
	if err != nil {
		return nil, err
	}
	outgoingID := conv.GetDefaultOutgoingID()
	simPayload := c.cache.sim(outgoingID).GetSIMData().GetSIMPayload()
	isRCS := conv.GetType() == gmproto.ConversationType_RCS

	newRequest := func(tmpID string, infos []*gmproto.MessageInfo) *gmproto.SendMessageRequest {
		req := &gmproto.SendMessageRequest{
			ConversationID: p.ConversationID,
			MessagePayload: &gmproto.MessagePayload{
				TmpID:          tmpID,
				ConversationID: p.ConversationID,
				ParticipantID:  outgoingID,
				TmpID2:         tmpID,
				MessageInfo:    infos,
			},
			SIMPayload: simPayload,
			TmpID:      tmpID,
		}
		// Replies only exist in RCS; the bridge drops them for SMS/MMS too.
		if p.ReplyToID != nil && *p.ReplyToID != "" && isRCS {
			req.Reply = &gmproto.ReplyPayload{MessageID: *p.ReplyToID}
		}
		return req
	}
	textInfo := func() *gmproto.MessageInfo {
		return &gmproto.MessageInfo{Data: &gmproto.MessageInfo_MessageContent{MessageContent: &gmproto.MessageContent{Content: p.Text}}}
	}

	// One send per attachment (the bridge's model: one media part per message).
	// The text rides along with the first attachment as its caption.
	var requests []*gmproto.SendMessageRequest
	if len(attachments) == 0 {
		requests = append(requests, newRequest(p.TmpID, []*gmproto.MessageInfo{textInfo()}))
	}
	for i, a := range attachments {
		media, err := cli.UploadMedia(ctx, a.data, a.name, a.mime)
		if err != nil {
			return nil, err
		}
		tmpID := p.TmpID
		if i > 0 {
			tmpID = p.TmpID + "_" + strconv.Itoa(i)
		}
		infos := []*gmproto.MessageInfo{{Data: &gmproto.MessageInfo_MediaContent{MediaContent: media}}}
		if i == 0 && strings.TrimSpace(p.Text) != "" {
			infos = append(infos, textInfo())
		}
		requests = append(requests, newRequest(tmpID, infos))
	}
	for _, req := range requests {
		if err := c.sendWithRetry(ctx, cli, req); err != nil {
			return nil, err
		}
	}
	// SendMessageResponse carries no message ID; the real ID arrives in the message event with this tmpID.
	return map[string]any{"messageID": nil}, nil
}

func (c *Core) sendWithRetry(ctx context.Context, cli *libgm.Client, req *gmproto.SendMessageRequest) error {
	resp, err := cli.SendMessage(ctx, req)
	for attempt := 0; err == nil && isTransientSendFailure(resp.GetStatus()) && attempt < len(sendRetryBackoff); attempt++ {
		c.log.Warn().Str("response_status", resp.GetStatus().String()).Int("attempt", attempt+1).Msg("phone rejected send with a transient status, retrying")
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(sendRetryBackoff[attempt]):
		}
		resp, err = cli.SendMessage(ctx, req)
	}
	if err != nil {
		return err
	}
	if resp.GetStatus() != gmproto.SendMessageResponse_SUCCESS {
		msg := "the phone refused to send the message (" + resp.GetStatus().String() + ")"
		if resp.GetStatus() == gmproto.SendMessageResponse_FAILURE_4 {
			msg += "; Google Messages may not be the default SMS app"
		}
		return newErr(codeInternal, msg)
	}
	return nil
}

type messageReactParams struct {
	MessageID      string `json:"messageID"`
	Emoji          string `json:"emoji"`
	Action         string `json:"action"`
	ConversationID string `json:"conversationID"` // optional: picks the conversation's SIM
}

func methodMessageReact(c *Core, params json.RawMessage) (any, error) {
	var p messageReactParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if err := requireID("messageID", p.MessageID); err != nil {
		return nil, err
	}
	if strings.TrimSpace(p.Emoji) == "" || len(p.Emoji) > 64 {
		return nil, errBadRequest("emoji is required")
	}
	var action gmproto.SendReactionRequest_Action
	switch p.Action {
	case "add":
		action = gmproto.SendReactionRequest_ADD
	case "remove":
		action = gmproto.SendReactionRequest_REMOVE
	case "switch":
		action = gmproto.SendReactionRequest_SWITCH
	default:
		return nil, errBadRequest("action must be add, remove or switch")
	}
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	outgoing := ""
	if conv := c.cache.conversation(p.ConversationID); conv != nil {
		outgoing = conv.GetDefaultOutgoingID()
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()
	resp, err := cli.SendReaction(ctx, &gmproto.SendReactionRequest{
		MessageID:    p.MessageID,
		ReactionData: gmproto.MakeReactionData(variationselector.FullyQualify(p.Emoji)),
		Action:       action,
		SIMPayload:   c.cache.sim(outgoing).GetSIMData().GetSIMPayload(),
	})
	if err != nil {
		return nil, err
	}
	if !resp.GetSuccess() {
		return nil, errPhoneRejected
	}
	return struct{}{}, nil
}

type messageIDParams struct {
	MessageID string `json:"messageID"`
}

func methodMessageDelete(c *Core, params json.RawMessage) (any, error) {
	var p messageIDParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if err := requireID("messageID", p.MessageID); err != nil {
		return nil, err
	}
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()
	resp, err := cli.DeleteMessage(ctx, p.MessageID)
	if err != nil {
		return nil, err
	}
	if !resp.GetSuccess() {
		return nil, errPhoneRejected
	}
	return struct{}{}, nil
}

type markReadParams struct {
	ConversationID string `json:"conversationID"`
	MessageID      string `json:"messageID"`
}

func methodMessageMarkRead(c *Core, params json.RawMessage) (any, error) {
	var p markReadParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if err := requireID("conversationID", p.ConversationID); err != nil {
		return nil, err
	}
	if err := requireID("messageID", p.MessageID); err != nil {
		return nil, err
	}
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()
	return struct{}{}, cli.MarkRead(ctx, p.ConversationID, p.MessageID)
}

type typingParams struct {
	ConversationID string `json:"conversationID"`
	Typing         *bool  `json:"typing"`
}

func methodTypingSet(c *Core, params json.RawMessage) (any, error) {
	var p typingParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if err := requireID("conversationID", p.ConversationID); err != nil {
		return nil, err
	}
	if p.Typing == nil {
		return nil, errBadRequest("typing is required")
	}
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	conv := c.cache.conversation(p.ConversationID)
	// Typing only exists in RCS (the bridge sends nothing for SMS).
	if conv != nil && conv.GetType() != gmproto.ConversationType_RCS {
		return struct{}{}, nil
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()
	sim := c.cache.sim(conv.GetDefaultOutgoingID())
	return struct{}{}, cli.SetTyping(ctx, p.ConversationID, *p.Typing, sim.GetSIMData().GetSIMPayload())
}

// ---- media ----

type mediaDownloadParams struct {
	MediaID string `json:"mediaID"`
	Key     string `json:"key"`
	Mime    string `json:"mime"`
}

func methodMediaDownload(c *Core, params json.RawMessage) (any, error) {
	var p mediaDownloadParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if err := requireID("mediaID", p.MediaID); err != nil {
		return nil, err
	}
	key, err := base64.StdEncoding.DecodeString(p.Key)
	if err != nil || len(key) == 0 || len(key) > 64 {
		return nil, errBadRequest("key must be a base64 media key")
	}
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(uploadTimeout)
	defer cancel()
	body, err := cli.DownloadMedia(ctx, p.MediaID, key)
	if err != nil {
		return nil, err
	}
	defer body.Close()
	data, err := io.ReadAll(io.LimitReader(body, maxAttachmentBytes+1))
	if err != nil {
		return nil, err
	}
	if len(data) > maxAttachmentBytes {
		return nil, newErr(codeInternal, "media is larger than 100 MB")
	}
	mime := p.Mime
	if mime == "" || strings.HasSuffix(mime, "/*") {
		mime = http.DetectContentType(data)
	}
	return map[string]string{"data": base64.StdEncoding.EncodeToString(data), "mime": mime}, nil
}

type fullSizeParams struct {
	MessageID       string `json:"messageID"`
	ActionMessageID string `json:"actionMessageID"`
}

func methodMediaFullSize(c *Core, params json.RawMessage) (any, error) {
	var p fullSizeParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if err := requireID("messageID", p.MessageID); err != nil {
		return nil, err
	}
	if err := requireID("actionMessageID", p.ActionMessageID); err != nil {
		return nil, err
	}
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()
	_, err = cli.GetFullSizeImage(ctx, p.MessageID, p.ActionMessageID)
	return struct{}{}, err
}

type avatarsParams struct {
	ParticipantIDs []string `json:"participantIDs"`
}

func methodAvatarsGet(c *Core, params json.RawMessage) (any, error) {
	var p avatarsParams
	if err := decodeParams(params, &p); err != nil {
		return nil, err
	}
	if len(p.ParticipantIDs) == 0 || len(p.ParticipantIDs) > 100 {
		return nil, errBadRequest("participantIDs must have 1 to 100 entries")
	}
	for _, id := range p.ParticipantIDs {
		if err := requireID("participantIDs entry", id); err != nil {
			return nil, err
		}
	}
	ids := slices.Compact(slices.Sorted(slices.Values(p.ParticipantIDs)))
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()
	resp, err := cli.GetParticipantThumbnail(ctx, ids...)
	if err != nil {
		return nil, err
	}
	avatars := make(map[string]string)
	for _, thumb := range resp.GetThumbnail() {
		if img := thumb.GetData().GetImageBuffer(); len(img) > 0 && thumb.GetIdentifier() != "" {
			avatars[thumb.GetIdentifier()] = base64.StdEncoding.EncodeToString(img)
		}
	}
	return map[string]any{"avatars": avatars}, nil
}

// ---- contacts ----

func methodContactsList(c *Core, _ json.RawMessage) (any, error) {
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()
	resp, err := cli.ListContacts(ctx)
	if err != nil {
		return nil, err
	}
	return map[string]any{"contacts": convertContacts(resp.GetContacts())}, nil
}

func methodContactsTop(c *Core, _ json.RawMessage) (any, error) {
	cli, err := c.client()
	if err != nil {
		return nil, err
	}
	ctx, cancel := c.reqCtx(phoneTimeout)
	defer cancel()
	resp, err := cli.ListTopContacts(ctx)
	if err != nil {
		return nil, err
	}
	return map[string]any{"contacts": convertContacts(resp.GetContacts())}, nil
}

func convertContacts(in []*gmproto.Contact) []Contact {
	out := make([]Contact, 0, len(in))
	for _, ct := range in {
		out = append(out, convertContact(ct))
	}
	return out
}
