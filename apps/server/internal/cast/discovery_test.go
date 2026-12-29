package cast

import (
	"encoding/binary"
	"testing"

	"golang.org/x/net/dns/dnsmessage"
)

func TestMDNSAccumulatorMultiPacketAndFallbacks(t *testing.T) {
	ptrName, _ := dnsmessage.NewName("_googlecast._tcp.local.")
	svcName, _ := dnsmessage.NewName("LivingRoom._googlecast._tcp.local.")
	hostName, _ := dnsmessage.NewName("livingroom.local.")

	// Packet 1: PTR + SRV + partial TXT (no A record yet).
	pkt1Msg := dnsmessage.Message{
		Header: dnsmessage.Header{Response: true, Authoritative: true},
		Answers: []dnsmessage.Resource{
			{
				Header: dnsmessage.ResourceHeader{Name: ptrName, Type: dnsmessage.TypePTR, Class: dnsmessage.ClassINET, TTL: 120},
				Body:   &dnsmessage.PTRResource{PTR: svcName},
			},
			{
				Header: dnsmessage.ResourceHeader{Name: svcName, Type: dnsmessage.TypeSRV, Class: dnsmessage.ClassINET, TTL: 120},
				Body:   &dnsmessage.SRVResource{Port: 8009, Target: hostName},
			},
			{
				Header: dnsmessage.ResourceHeader{Name: svcName, Type: dnsmessage.TypeTXT, Class: dnsmessage.ClassINET, TTL: 120},
				Body:   &dnsmessage.TXTResource{TXT: []string{"id=tv-001", "fn=Living Room TV"}},
			},
		},
	}
	pkt1, err := pkt1Msg.Pack()
	if err != nil {
		t.Fatalf("pack pkt1: %v", err)
	}

	acc := newMDNSAccumulator()
	followUps := acc.ingestPacket(pkt1, "192.168.1.42")
	if len(followUps) == 0 {
		t.Fatalf("expected follow-up query for missing A record")
	}

	// Sender IP fallback works immediately even before A record arrives.
	devs := acc.devices()
	if len(devs) != 1 || devs[0].Host != "192.168.1.42" || devs[0].ID != "tv-001" {
		t.Fatalf("expected sender-IP fallback device, got %+v", devs)
	}

	// Packet 2: link-local A record (169.254.1.2) + remaining TXT fields.
	pkt2Msg := dnsmessage.Message{
		Header: dnsmessage.Header{Response: true, Authoritative: true},
		Answers: []dnsmessage.Resource{
			{
				Header: dnsmessage.ResourceHeader{Name: svcName, Type: dnsmessage.TypeTXT, Class: dnsmessage.ClassINET, TTL: 120},
				Body:   &dnsmessage.TXTResource{TXT: []string{"md=Google TV", "ca=196613"}},
			},
		},
		Additionals: []dnsmessage.Resource{
			{
				Header: dnsmessage.ResourceHeader{Name: hostName, Type: dnsmessage.TypeA, Class: dnsmessage.ClassINET, TTL: 120},
				Body:   &dnsmessage.AResource{A: [4]byte{169, 254, 1, 2}},
			},
		},
	}
	pkt2, err := pkt2Msg.Pack()
	if err != nil {
		t.Fatalf("pack pkt2: %v", err)
	}
	acc.ingestPacket(pkt2, "192.168.1.42")

	// Packet 3: routable IPv4 should override link-local 169.254.1.2.
	pkt3Msg := dnsmessage.Message{
		Header: dnsmessage.Header{Response: true, Authoritative: true},
		Answers: []dnsmessage.Resource{
			{
				Header: dnsmessage.ResourceHeader{Name: hostName, Type: dnsmessage.TypeA, Class: dnsmessage.ClassINET, TTL: 120},
				Body:   &dnsmessage.AResource{A: [4]byte{192, 168, 1, 55}},
			},
		},
	}
	pkt3, err := pkt3Msg.Pack()
	if err != nil {
		t.Fatalf("pack pkt3: %v", err)
	}
	acc.ingestPacket(pkt3, "192.168.1.55")

	devs = acc.devices()
	if len(devs) != 1 {
		t.Fatalf("expected 1 merged device, got %d", len(devs))
	}
	d := devs[0]
	if d.Host != "192.168.1.55" || d.Model != "Google TV" || !d.HasVideo || !d.HasAudio {
		t.Fatalf("unexpected merged device: %+v", d)
	}
}

func TestUnmarshalCastMessageSkipsUnknownFixedFields(t *testing.T) {
	base := &CastMessage{
		ProtocolVersion: ProtocolVersionCastV2,
		SourceID:        "sender-shelfd",
		DestinationID:   "receiver-0",
		Namespace:       NamespaceHeartbeat,
		PayloadType:     PayloadTypeString,
		PayloadUTF8:     `{"type":"PONG"}`,
	}
	raw, err := MarshalCastMessage(base)
	if err != nil {
		t.Fatalf("MarshalCastMessage: %v", err)
	}
	// Append unknown field 10 (wire type 1 = 64-bit) and field 11 (wire type 5 = 32-bit).
	raw = binary.AppendUvarint(raw, (10<<3)|1)
	raw = append(raw, 1, 2, 3, 4, 5, 6, 7, 8)
	raw = binary.AppendUvarint(raw, (11<<3)|5)
	raw = append(raw, 9, 10, 11, 12)

	got, err := UnmarshalCastMessage(raw)
	if err != nil {
		t.Fatalf("expected unknown fixed fields to be skipped, got err: %v", err)
	}
	if got.PayloadUTF8 != base.PayloadUTF8 || got.SourceID != base.SourceID {
		t.Fatalf("decoded message mismatch: got %+v", got)
	}

	// Truncated 64-bit field must still return an error.
	bad := append([]byte(nil), raw[:len(raw)-14]...)
	bad = binary.AppendUvarint(bad, (12<<3)|1)
	bad = append(bad, 1, 2, 3)
	if _, err := UnmarshalCastMessage(bad); err == nil {
		t.Fatalf("expected error on truncated 64-bit field")
	}
}

func TestParseReceiverStatusForAppMatchesTarget(t *testing.T) {
	body := map[string]any{
		"status": map[string]any{
			"applications": []any{
				map[string]any{"appId": "OTHER", "sessionId": "s-other", "transportId": "t-other"},
				map[string]any{"appId": DefaultMediaReceiverAppID, "sessionId": "s-cast", "transportId": "t-cast"},
			},
			"volume": map[string]any{"level": 0.5, "muted": false},
		},
	}
	rs := parseReceiverStatusForApp(body, DefaultMediaReceiverAppID)
	if rs.AppID != DefaultMediaReceiverAppID || rs.SessionID != "s-cast" || rs.TransportID != "t-cast" {
		t.Fatalf("expected matched app, got %+v", rs)
	}
}
