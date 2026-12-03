package main

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"

	"github.com/rs/zerolog"
	"go.mau.fi/mautrix-gmessages/pkg/libgm/gmproto"
)

func TestStatusMapping(t *testing.T) {
	cases := map[gmproto.MessageStatusType]string{
		gmproto.MessageStatusType_OUTGOING_SENDING:                   "sending",
		gmproto.MessageStatusType_OUTGOING_YET_TO_SEND:               "sending",
		gmproto.MessageStatusType_OUTGOING_COMPLETE:                  "sent",
		gmproto.MessageStatusType_OUTGOING_DELIVERED:                 "delivered",
		gmproto.MessageStatusType_OUTGOING_DISPLAYED:                 "read",
		gmproto.MessageStatusType_OUTGOING_FAILED_GENERIC:            "failed",
		gmproto.MessageStatusType_OUTGOING_FAILED_TOO_LARGE:          "failed",
		gmproto.MessageStatusType_OUTGOING_FAILED_RECIPIENT_LOST_RCS: "failed",
		gmproto.MessageStatusType_OUTGOING_CANCELED:                  "failed",
		gmproto.MessageStatusType_INCOMING_COMPLETE:                  "received",
		gmproto.MessageStatusType_INCOMING_AUTO_DOWNLOADING:          "received",
		gmproto.MessageStatusType_INCOMING_DELETED:                   "deleted",
		gmproto.MessageStatusType_MESSAGE_DELETED:                    "deleted",
		gmproto.MessageStatusType_TOMBSTONE_GROUP_RENAMED_GLOBAL:     "received",
	}
	for in, want := range cases {
		if got := statusFor(in, in < 100); got != want {
			t.Errorf("%s: got %s want %s", in, got, want)
		}
	}
}

func TestConvertMessage(t *testing.T) {
	c := &Core{cache: newCache()}
	c.cache.putConversation(&gmproto.Conversation{
		ConversationID: "c1", Type: gmproto.ConversationType_RCS, DefaultOutgoingID: "9",
		Participants: []*gmproto.Participant{
			{ID: &gmproto.SmallInfo{ParticipantID: "9"}, IsMe: true},
			{ID: &gmproto.SmallInfo{ParticipantID: "5", Number: "+18165550000"}, IsVisible: true},
		},
	})
	msg := c.convertMessage(&gmproto.Message{
		MessageID: "m1", ConversationID: "c1", ParticipantID: "5", Timestamp: 1_700_000_000_123_456,
		TmpID:         "tmp_1",
		MessageStatus: &gmproto.MessageStatus{Status: gmproto.MessageStatusType_INCOMING_COMPLETE},
		Type:          4,
		MessageInfo: []*gmproto.MessageInfo{
			{Data: &gmproto.MessageInfo_MessageContent{MessageContent: &gmproto.MessageContent{Content: "hi"}}},
			{ActionMessageID: ptrTo("p2"), Data: &gmproto.MessageInfo_MediaContent{MediaContent: &gmproto.MediaContent{
				Format: gmproto.MediaFormats_IMAGE_JPEG, MediaID: "mid", DecryptionKey: []byte{1, 2},
				Dimensions: &gmproto.Dimensions{Width: 10, Height: 20},
			}}},
		},
		Reactions: []*gmproto.ReactionEntry{
			{Data: &gmproto.ReactionData{Type: gmproto.EmojiType_LIKE}, ParticipantIDs: []string{"5"}},
			{Data: &gmproto.ReactionData{Unicode: "👍", Type: gmproto.EmojiType_LIKE}, ParticipantIDs: []string{"9"}},
		},
		ReplyMessage: &gmproto.ReplyMessage{MessageID: "m0"},
	})
	if msg.Timestamp != 1_700_000_000_123 || msg.FromMe || msg.Status != "received" || msg.Text != "hi" || !msg.IsRCS {
		t.Fatalf("unexpected message: %+v", msg)
	}
	if len(msg.Media) != 1 || msg.Media[0].Mime != "image/jpeg" || msg.Media[0].Key != "AQI=" || !msg.Media[0].IsFullSize || msg.Media[0].ID != "p2" {
		t.Fatalf("unexpected media: %+v", msg.Media)
	}
	if len(msg.Reactions) != 1 || len(msg.Reactions[0].ParticipantIDs) != 2 || !msg.Reactions[0].Mine {
		t.Fatalf("unexpected reactions: %+v", msg.Reactions)
	}
	if msg.ReplyToID == nil || *msg.ReplyToID != "m0" || msg.TmpID == nil || *msg.TmpID != "tmp_1" {
		t.Fatalf("reply/tmp: %+v", msg)
	}
	raw, _ := json.Marshal(msg)
	for _, key := range []string{`"media":[`, `"reactions":[`, `"isSystem":false`} {
		if !strings.Contains(string(raw), key) {
			t.Errorf("JSON missing %s: %s", key, raw)
		}
	}
}

func TestConvertConversationFolder(t *testing.T) {
	c := &Core{cache: newCache()}
	conv := c.convertConversation(&gmproto.Conversation{
		ConversationID: "c", Status: gmproto.ConversationStatus_BLOCKED_FOLDER, AvatarHexColor: "ff0000",
		LastMessageTimestamp: 5_000_000,
	})
	if conv.Folder != "spam_blocked" || conv.AvatarColor != "#ff0000" || conv.Timestamp != 5000 || conv.LatestMessage != nil {
		t.Fatalf("unexpected: %+v", conv)
	}
}

func TestCursorRoundTrip(t *testing.T) {
	enc := encodeCursor(&gmproto.Cursor{LastItemID: "18446744073709551615", LastItemTimestamp: 1700000000000})
	if enc == nil {
		t.Fatal("nil cursor")
	}
	dec, err := decodeCursor(enc)
	if err != nil || dec.GetLastItemID() != "18446744073709551615" || dec.GetLastItemTimestamp() != 1700000000000 {
		t.Fatalf("round trip: %v %v", dec, err)
	}
	if _, err := decodeCursor(ptrTo("***")); err == nil {
		t.Fatal("bad cursor accepted")
	}
}

func TestSanitizerRedactsLibgmFields(t *testing.T) {
	var buf bytes.Buffer
	log := zerolog.New(sanitizer{w: &buf})
	log.Warn().Str("data", "c2VjcmV0").Str("url", "https://x/?token=1").Any("devices", []string{"a"}).
		Int("status_code", 401).Str("message_action", "GET_UPDATES").Msg("Got unknown event type")
	out := buf.String()
	if strings.Contains(out, "c2VjcmV0") || strings.Contains(out, "token=1") || strings.Contains(out, `"a"`) {
		t.Fatalf("sensitive value leaked: %s", out)
	}
	if !strings.Contains(out, `"status_code":401`) || !strings.Contains(out, "GET_UPDATES") || !strings.Contains(out, "Got unknown event type") {
		t.Fatalf("safe fields dropped: %s", out)
	}
}

func ptrTo[T any](v T) *T { return &v }
