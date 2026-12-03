package main

import (
	"encoding/base64"
	"sort"
	"strings"
	"sync"

	"go.mau.fi/mautrix-gmessages/pkg/libgm"
	"go.mau.fi/mautrix-gmessages/pkg/libgm/gmproto"
	"google.golang.org/protobuf/proto"
)

// ---- in-memory cache ----

const maxCachedConversations = 5000

// cache remembers conversations (for self participant, SIM and type lookups)
// and the SIM list from the last settings event. Memory only.
type cache struct {
	mu    sync.RWMutex
	convs map[string]*gmproto.Conversation
	sims  map[string]*gmproto.SIMCard // keyed by the SIM's self participant ID
	self  map[string]bool             // participant IDs that are this phone's user
}

func newCache() *cache {
	return &cache{
		convs: make(map[string]*gmproto.Conversation),
		sims:  make(map[string]*gmproto.SIMCard),
		self:  map[string]bool{"1": true},
	}
}

func (ca *cache) reset() {
	ca.mu.Lock()
	defer ca.mu.Unlock()
	ca.convs = make(map[string]*gmproto.Conversation)
	ca.sims = make(map[string]*gmproto.SIMCard)
	ca.self = map[string]bool{"1": true}
}

func (ca *cache) putConversation(conv *gmproto.Conversation) {
	if conv == nil || conv.GetConversationID() == "" {
		return
	}
	ca.mu.Lock()
	defer ca.mu.Unlock()
	if len(ca.convs) >= maxCachedConversations {
		if _, exists := ca.convs[conv.GetConversationID()]; !exists {
			ca.convs = make(map[string]*gmproto.Conversation)
		}
	}
	ca.convs[conv.GetConversationID()] = conv
	for _, p := range conv.GetParticipants() {
		if p.GetIsMe() && p.GetID().GetParticipantID() != "" {
			ca.self[p.GetID().GetParticipantID()] = true
		}
	}
}

func (ca *cache) conversation(id string) *gmproto.Conversation {
	ca.mu.RLock()
	defer ca.mu.RUnlock()
	return ca.convs[id]
}

func (ca *cache) putSettings(s *gmproto.Settings) {
	if s.GetSIMCards() == nil {
		return
	}
	ca.mu.Lock()
	defer ca.mu.Unlock()
	ca.sims = make(map[string]*gmproto.SIMCard)
	for _, sim := range s.GetSIMCards() {
		id := sim.GetSIMParticipant().GetID()
		ca.sims[id] = sim
		if id != "" {
			ca.self[id] = true
		}
	}
}

func (ca *cache) sim(participantID string) *gmproto.SIMCard {
	ca.mu.RLock()
	defer ca.mu.RUnlock()
	if sim, ok := ca.sims[participantID]; ok {
		return sim
	}
	if len(ca.sims) == 1 {
		for _, sim := range ca.sims {
			return sim
		}
	}
	return nil
}

func (ca *cache) isSelf(participantID string, conv *gmproto.Conversation) bool {
	if participantID == "" {
		return false
	}
	ca.mu.RLock()
	known := ca.self[participantID]
	ca.mu.RUnlock()
	if known {
		return true
	}
	for _, p := range conv.GetParticipants() {
		if p.GetID().GetParticipantID() == participantID {
			return p.GetIsMe()
		}
	}
	return false
}

// ---- protocol types ----

type Conversation struct {
	ID                  string         `json:"id"`
	Name                string         `json:"name"`
	IsGroup             bool           `json:"isGroup"`
	IsRCS               bool           `json:"isRCS"`
	Unread              bool           `json:"unread"`
	Timestamp           int64          `json:"timestamp"`
	Folder              string         `json:"folder"`
	Deleted             bool           `json:"deleted"`
	Muted               bool           `json:"muted"`
	ReadOnly            bool           `json:"readOnly"`
	Pinned              bool           `json:"pinned"`
	AvatarColor         string         `json:"avatarColor"`
	AvatarParticipantID *string        `json:"avatarParticipantID,omitempty"`
	LatestMessage       *LatestMessage `json:"latestMessage"`
	Participants        []Participant  `json:"participants"`
	SelfParticipantID   *string        `json:"selfParticipantID,omitempty"`
}

type LatestMessage struct {
	ID         string  `json:"id"`
	Text       string  `json:"text"`
	FromMe     bool    `json:"fromMe"`
	Timestamp  int64   `json:"timestamp"`
	Status     string  `json:"status"`
	HasMedia   bool    `json:"hasMedia"`
	SenderName *string `json:"senderName,omitempty"`
}

type Participant struct {
	ID          string  `json:"id"`
	Name        string  `json:"name"`
	FirstName   *string `json:"firstName,omitempty"`
	Number      string  `json:"number"`
	E164        *string `json:"e164,omitempty"`
	IsMe        bool    `json:"isMe"`
	AvatarColor string  `json:"avatarColor"`
	AvatarID    *string `json:"avatarID,omitempty"`
	IsVisible   bool    `json:"isVisible"`
}

type Message struct {
	ID             string     `json:"id"`
	TmpID          *string    `json:"tmpID,omitempty"`
	ConversationID string     `json:"conversationID"`
	ParticipantID  string     `json:"participantID"`
	FromMe         bool       `json:"fromMe"`
	Timestamp      int64      `json:"timestamp"`
	Status         string     `json:"status"`
	StatusDetail   *string    `json:"statusDetail,omitempty"`
	Text           string     `json:"text"`
	Subject        *string    `json:"subject,omitempty"`
	Media          []Media    `json:"media"`
	Reactions      []Reaction `json:"reactions"`
	ReplyToID      *string    `json:"replyToID,omitempty"`
	IsSystem       bool       `json:"isSystem"`
	IsRCS          bool       `json:"isRCS"`
}

type Media struct {
	ID               string  `json:"id"`
	MediaID          string  `json:"mediaID"`
	Key              string  `json:"key"`
	Mime             string  `json:"mime"`
	Name             string  `json:"name"`
	Size             int64   `json:"size"`
	Width            *int64  `json:"width,omitempty"`
	Height           *int64  `json:"height,omitempty"`
	ThumbnailMediaID *string `json:"thumbnailMediaID,omitempty"`
	ThumbnailKey     *string `json:"thumbnailKey,omitempty"`
	IsFullSize       bool    `json:"isFullSize"`
	Data             *string `json:"data,omitempty"` // inline bytes, only when the phone sent them inline
}

type Reaction struct {
	Emoji          string   `json:"emoji"`
	ParticipantIDs []string `json:"participantIDs"`
	Mine           bool     `json:"mine"`
}

type Contact struct {
	ID            string  `json:"id"`
	Name          string  `json:"name"`
	Number        string  `json:"number"`
	AvatarColor   string  `json:"avatarColor"`
	ParticipantID *string `json:"participantID,omitempty"`
}

type SIM struct {
	Slot   int32  `json:"slot"`
	Name   string `json:"name"`
	Number string `json:"number"`
	Color  string `json:"color"`
}

type Settings struct {
	SIMs             []SIM `json:"sims"`
	RCSEnabled       bool  `json:"rcsEnabled"`
	ReadReceipts     bool  `json:"readReceipts"`
	TypingIndicators bool  `json:"typingIndicators"`
}

type Typing struct {
	ConversationID string  `json:"conversationID"`
	ParticipantID  *string `json:"participantID"`
	Typing         bool    `json:"typing"`
}

// ---- helpers ----

func strPtr(s string) *string {
	if s == "" {
		return nil
	}
	return &s
}

func microsToMillis(us int64) int64 { return us / 1000 }

func color(hex string) string {
	hex = strings.TrimSpace(hex)
	if hex == "" || strings.HasPrefix(hex, "#") {
		return hex
	}
	return "#" + hex
}

func folderFor(status gmproto.ConversationStatus) (folder string, deleted bool) {
	switch status {
	case gmproto.ConversationStatus_ARCHIVED, gmproto.ConversationStatus_KEEP_ARCHIVED:
		return "archive", false
	case gmproto.ConversationStatus_SPAM_FOLDER, gmproto.ConversationStatus_BLOCKED_FOLDER:
		return "spam_blocked", false
	case gmproto.ConversationStatus_DELETED, gmproto.ConversationStatus_TRASH_FOLDER:
		return "inbox", true
	default:
		return "inbox", false
	}
}

// statusFor maps libgm's message status onto the protocol's seven states.
// 1-99 are outgoing, 100-199 incoming, 200-299 tombstones (system lines), 300 deleted.
func statusFor(s gmproto.MessageStatusType, fromMe bool) string {
	switch s {
	case gmproto.MessageStatusType_OUTGOING_COMPLETE, gmproto.MessageStatusType_OUTGOING_NOT_DELIVERED_YET:
		return "sent"
	case gmproto.MessageStatusType_OUTGOING_DELIVERED:
		return "delivered"
	case gmproto.MessageStatusType_OUTGOING_DISPLAYED:
		return "read"
	case gmproto.MessageStatusType_OUTGOING_DRAFT, gmproto.MessageStatusType_OUTGOING_YET_TO_SEND,
		gmproto.MessageStatusType_OUTGOING_SENDING, gmproto.MessageStatusType_OUTGOING_RESENDING,
		gmproto.MessageStatusType_OUTGOING_AWAITING_RETRY, gmproto.MessageStatusType_OUTGOING_SEND_AFTER_PROCESSING,
		gmproto.MessageStatusType_OUTGOING_REVOCATION_PENDING, gmproto.MessageStatusType_OUTGOING_SCHEDULED,
		gmproto.MessageStatusType_OUTGOING_VALIDATING:
		return "sending"
	case gmproto.MessageStatusType_OUTGOING_DELETED, gmproto.MessageStatusType_INCOMING_DELETED,
		gmproto.MessageStatusType_MESSAGE_DELETED:
		return "deleted"
	}
	switch {
	case s >= 1 && s < 100:
		// Every remaining outgoing status is a failure (OUTGOING_FAILED_*, CANCELED, RESTRICTED...).
		return "failed"
	case s >= 100 && s < 300:
		return "received"
	case fromMe:
		return "sent"
	default:
		return "received"
	}
}

// statusDetail gives a human reason for failures and pending incoming media.
func statusDetail(s gmproto.MessageStatusType, errMsg string) string {
	switch s {
	case gmproto.MessageStatusType_OUTGOING_FAILED_TOO_LARGE:
		return "too large"
	case gmproto.MessageStatusType_OUTGOING_FAILED_RECIPIENT_LOST_RCS:
		return "recipient lost RCS support"
	case gmproto.MessageStatusType_OUTGOING_FAILED_RECIPIENT_LOST_ENCRYPTION:
		return "recipient lost encryption support"
	case gmproto.MessageStatusType_OUTGOING_FAILED_RECIPIENT_DID_NOT_DECRYPT,
		gmproto.MessageStatusType_OUTGOING_FAILED_RECIPIENT_DID_NOT_DECRYPT_NO_MORE_RETRY:
		return "recipient failed to decrypt message"
	case gmproto.MessageStatusType_OUTGOING_FAILED_TO_ENCRYPT:
		return "failed to encrypt message"
	case gmproto.MessageStatusType_OUTGOING_FAILED_RECIPIENT_NEGATIVE_DELIVERY:
		return "message delivery failed"
	case gmproto.MessageStatusType_OUTGOING_FAILED_GENERIC:
		return "carrier error, check Google Messages on the phone and try again"
	case gmproto.MessageStatusType_OUTGOING_FAILED_NO_RETRY_NO_FALLBACK:
		return "could not send and no fallback is available"
	case gmproto.MessageStatusType_OUTGOING_FAILED_EMERGENCY_NUMBER:
		return "emergency number error"
	case gmproto.MessageStatusType_OUTGOING_CANCELED:
		return "canceled"
	case gmproto.MessageStatusType_OUTGOING_RESTRICTED:
		return "restricted"
	case gmproto.MessageStatusType_INCOMING_YET_TO_MANUAL_DOWNLOAD:
		return "attachment not downloaded yet on the phone"
	case gmproto.MessageStatusType_INCOMING_MANUAL_DOWNLOADING, gmproto.MessageStatusType_INCOMING_AUTO_DOWNLOADING,
		gmproto.MessageStatusType_INCOMING_RETRYING_MANUAL_DOWNLOAD, gmproto.MessageStatusType_INCOMING_RETRYING_AUTO_DOWNLOAD,
		gmproto.MessageStatusType_INCOMING_AWAITING_AUTO_DOWNLOAD:
		return "attachment downloading on the phone"
	case gmproto.MessageStatusType_INCOMING_DOWNLOAD_FAILED:
		return "attachment download failed on the phone"
	case gmproto.MessageStatusType_INCOMING_DOWNLOAD_FAILED_TOO_LARGE:
		return "attachment too large to download"
	case gmproto.MessageStatusType_INCOMING_DOWNLOAD_FAILED_SIM_HAS_NO_DATA:
		return "attachment download failed: the SIM has no mobile data"
	case gmproto.MessageStatusType_INCOMING_DOWNLOAD_CANCELED:
		return "attachment download canceled"
	case gmproto.MessageStatusType_INCOMING_EXPIRED_OR_NOT_AVAILABLE:
		return "attachment expired or not available"
	}
	if s >= 1 && s < 100 && statusFor(s, true) == "failed" {
		if errMsg != "" {
			return errMsg
		}
		return "failed to send"
	}
	return ""
}

func isTombstone(s gmproto.MessageStatusType) bool { return s >= 200 && s < 300 }

func mimeFor(m *gmproto.MediaContent) string {
	if t, ok := libgm.FormatToMediaType[m.GetFormat()]; ok && t.Format != "" {
		return t.Format
	}
	if m.GetMimeType() != "" {
		return m.GetMimeType()
	}
	switch m.GetFormat() {
	case gmproto.MediaFormats_IMAGE_UNSPECIFIED:
		return "image/*"
	case gmproto.MediaFormats_VIDEO_UNSPECIFIED:
		return "video/*"
	case gmproto.MediaFormats_AUDIO_UNSPECIFIED:
		return "audio/*"
	}
	return "application/octet-stream"
}

func reactionEmoji(d *gmproto.ReactionData) string {
	switch d.GetType() {
	case gmproto.EmojiType_EMOTIFY:
		return "" // custom sticker-style reactions have no text form
	case gmproto.EmojiType_CUSTOM:
		return d.GetUnicode()
	default:
		if e := d.GetType().Unicode(); e != "" {
			return e
		}
		return d.GetUnicode()
	}
}

// ---- conversions ----

func (c *Core) convertConversation(conv *gmproto.Conversation) Conversation {
	folder, deleted := folderFor(conv.GetStatus())
	out := Conversation{
		ID:           conv.GetConversationID(),
		Name:         conv.GetName(),
		IsGroup:      conv.GetIsGroupChat(),
		IsRCS:        conv.GetType() == gmproto.ConversationType_RCS,
		Unread:       conv.GetUnread(),
		Timestamp:    microsToMillis(conv.GetLastMessageTimestamp()),
		Folder:       folder,
		Deleted:      deleted,
		ReadOnly:     conv.GetReadOnly(),
		Pinned:       conv.GetPinned(),
		AvatarColor:  color(conv.GetAvatarHexColor()),
		Participants: make([]Participant, 0, len(conv.GetParticipants())),
	}
	var self, other string
	visibleOthers := 0
	for _, p := range conv.GetParticipants() {
		out.Participants = append(out.Participants, convertParticipant(p))
		pid := p.GetID().GetParticipantID()
		if p.GetIsMe() {
			if self == "" {
				self = pid
			}
		} else if p.GetIsVisible() {
			visibleOthers++
			if other == "" {
				other = pid
			}
		}
	}
	if self == "" {
		self = conv.GetDefaultOutgoingID()
	}
	out.SelfParticipantID = strPtr(self)
	if !conv.GetIsGroupChat() && visibleOthers == 1 {
		out.AvatarParticipantID = strPtr(other)
	}
	if lm := conv.GetLatestMessage(); lm != nil {
		latest := &LatestMessage{
			ID:         conv.GetLatestMessageID(),
			Text:       lm.GetDisplayContent(),
			FromMe:     lm.GetFromMe() == 1,
			Timestamp:  out.Timestamp,
			SenderName: strPtr(lm.GetDisplayName()),
		}
		latest.Status = statusFor(lm.GetLatestMessageStatus().GetStatus(), latest.FromMe)
		out.LatestMessage = latest
	}
	return out
}

func convertParticipant(p *gmproto.Participant) Participant {
	number := p.GetFormattedNumber()
	if number == "" {
		number = p.GetID().GetNumber()
	}
	out := Participant{
		ID:          p.GetID().GetParticipantID(),
		Name:        p.GetFullName(),
		FirstName:   strPtr(p.GetFirstName()),
		Number:      number,
		IsMe:        p.GetIsMe(),
		AvatarColor: color(p.GetAvatarHexColor()),
		IsVisible:   p.GetIsVisible(),
	}
	if raw := p.GetID().GetNumber(); strings.HasPrefix(raw, "+") {
		out.E164 = &raw
	}
	return out
}

func (c *Core) convertMessage(m *gmproto.Message) Message {
	conv := c.cache.conversation(m.GetConversationID())
	st := m.GetMessageStatus().GetStatus()
	fromMe := false
	switch {
	case st >= 1 && st < 100:
		fromMe = true
	case st >= 100 && st < 200:
		fromMe = false
	default:
		fromMe = c.cache.isSelf(m.GetParticipantID(), conv)
	}
	msgType := m.GetType()
	out := Message{
		ID:             m.GetMessageID(),
		TmpID:          strPtr(m.GetTmpID()),
		ConversationID: m.GetConversationID(),
		ParticipantID:  m.GetParticipantID(),
		FromMe:         fromMe,
		Timestamp:      microsToMillis(m.GetTimestamp()),
		Status:         statusFor(st, fromMe),
		StatusDetail:   strPtr(statusDetail(st, m.GetMessageStatus().GetErrMsg())),
		Subject:        strPtr(m.GetSubject()),
		Media:          []Media{},
		Reactions:      []Reaction{},
		IsSystem:       isTombstone(st),
		IsRCS:          msgType != 1 && msgType != 2 && msgType != 3 && (msgType != 0 || (conv != nil && conv.GetType() == gmproto.ConversationType_RCS)),
	}
	if out.ParticipantID == "" && fromMe && conv != nil {
		out.ParticipantID = conv.GetDefaultOutgoingID()
	}
	if r := m.GetReplyMessage(); r != nil && r.GetMessageID() != "" {
		out.ReplyToID = strPtr(r.GetMessageID())
	}
	var texts []string
	for _, part := range m.GetMessageInfo() {
		switch data := part.GetData().(type) {
		case *gmproto.MessageInfo_MessageContent:
			if t := data.MessageContent.GetContent(); t != "" {
				texts = append(texts, t)
			}
		case *gmproto.MessageInfo_LocationContent:
			if t := data.LocationContent.GetMessageContent().GetContent(); t != "" {
				texts = append(texts, t)
			}
			if mc := data.LocationContent.GetMediaContent(); mc != nil {
				out.Media = append(out.Media, convertMedia(part.GetActionMessageID(), mc))
			}
		case *gmproto.MessageInfo_MediaContent:
			out.Media = append(out.Media, convertMedia(part.GetActionMessageID(), data.MediaContent))
		}
	}
	out.Text = strings.Join(texts, "\n")
	out.Reactions = c.convertReactions(m.GetReactions(), conv)
	return out
}

func convertMedia(partID string, mc *gmproto.MediaContent) Media {
	out := Media{
		ID:         partID,
		MediaID:    mc.GetMediaID(),
		Key:        base64.StdEncoding.EncodeToString(mc.GetDecryptionKey()),
		Mime:       mimeFor(mc),
		Name:       mc.GetMediaName(),
		Size:       mc.GetSize(),
		IsFullSize: mc.GetMediaID() != "",
	}
	if d := mc.GetDimensions(); d != nil && (d.GetWidth() > 0 || d.GetHeight() > 0) {
		w, h := d.GetWidth(), d.GetHeight()
		out.Width, out.Height = &w, &h
	}
	if mc.GetThumbnailMediaID() != "" {
		out.ThumbnailMediaID = strPtr(mc.GetThumbnailMediaID())
		key := base64.StdEncoding.EncodeToString(mc.GetThumbnailDecryptionKey())
		out.ThumbnailKey = &key
	}
	if inline := mc.GetMediaData(); len(inline) > 0 {
		enc := base64.StdEncoding.EncodeToString(inline)
		out.Data = &enc
	}
	return out
}

func (c *Core) convertReactions(entries []*gmproto.ReactionEntry, conv *gmproto.Conversation) []Reaction {
	byEmoji := make(map[string]*Reaction)
	var order []string
	for _, entry := range entries {
		emoji := reactionEmoji(entry.GetData())
		if emoji == "" {
			continue
		}
		r, ok := byEmoji[emoji]
		if !ok {
			r = &Reaction{Emoji: emoji, ParticipantIDs: []string{}}
			byEmoji[emoji] = r
			order = append(order, emoji)
		}
		for _, pid := range entry.GetParticipantIDs() {
			r.ParticipantIDs = append(r.ParticipantIDs, pid)
			if c.cache.isSelf(pid, conv) {
				r.Mine = true
			}
		}
	}
	out := make([]Reaction, 0, len(order))
	for _, e := range order {
		out = append(out, *byEmoji[e])
	}
	return out
}

func (c *Core) convertTyping(t *gmproto.TypingData) Typing {
	out := Typing{ConversationID: t.GetConversationID(), Typing: t.GetType() == gmproto.TypingTypes_STARTED_TYPING}
	conv := c.cache.conversation(t.GetConversationID())
	number := t.GetUser().GetNumber()
	if conv != nil && number != "" {
		var fallback string
		for _, p := range conv.GetParticipants() {
			if p.GetID().GetNumber() != number {
				continue
			}
			if p.GetIsVisible() {
				out.ParticipantID = strPtr(p.GetID().GetParticipantID())
				return out
			}
			fallback = p.GetID().GetParticipantID()
		}
		out.ParticipantID = strPtr(fallback)
	}
	return out
}

func convertSettings(s *gmproto.Settings) Settings {
	out := Settings{
		SIMs:             []SIM{},
		RCSEnabled:       s.GetRCSSettings().GetIsEnabled(),
		ReadReceipts:     s.GetRCSSettings().GetSendReadReceipts(),
		TypingIndicators: s.GetRCSSettings().GetShowTypingIndicators(),
	}
	for _, sim := range s.GetSIMCards() {
		data := sim.GetSIMData()
		out.SIMs = append(out.SIMs, SIM{
			Slot:   data.GetSIMPayload().GetSIMNumber(),
			Name:   data.GetCarrierName(),
			Number: data.GetFormattedPhoneNumber(),
			Color:  color(data.GetColorHex()),
		})
	}
	sort.Slice(out.SIMs, func(i, j int) bool { return out.SIMs[i].Slot < out.SIMs[j].Slot })
	return out
}

func convertContact(ct *gmproto.Contact) Contact {
	number := ct.GetNumber().GetFormattedNumber()
	if number == "" {
		number = ct.GetNumber().GetNumber()
	}
	id := ct.GetContactID()
	if id == "" {
		id = ct.GetParticipantID()
	}
	return Contact{
		ID:            id,
		Name:          ct.GetName(),
		Number:        number,
		AvatarColor:   color(ct.GetAvatarHexColor()),
		ParticipantID: strPtr(ct.GetParticipantID()),
	}
}

// ---- cursors: opaque base64 of the protobuf-encoded gmproto.Cursor ----

func encodeCursor(cur *gmproto.Cursor) *string {
	if cur == nil || (cur.GetLastItemID() == "" && cur.GetLastItemTimestamp() == 0) {
		return nil
	}
	raw, err := proto.Marshal(cur)
	if err != nil {
		return nil
	}
	s := base64.StdEncoding.EncodeToString(raw)
	return &s
}

func decodeCursor(s *string) (*gmproto.Cursor, error) {
	if s == nil || *s == "" {
		return nil, nil
	}
	raw, err := base64.StdEncoding.DecodeString(*s)
	if err != nil {
		return nil, errBadRequest("cursor is not valid base64")
	}
	var cur gmproto.Cursor
	if err := proto.Unmarshal(raw, &cur); err != nil {
		return nil, errBadRequest("cursor is not valid")
	}
	return &cur, nil
}
