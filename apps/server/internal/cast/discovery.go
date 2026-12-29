package cast

import (
	"context"
	"fmt"
	"net"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/net/dns/dnsmessage"
	"golang.org/x/net/ipv4"
)

const (
	mdnsServiceName       = "_googlecast._tcp.local."
	mdnsMulticastIP       = "224.0.0.251"
	mdnsPort              = 5353
	mdnsUnicastResponse   = 0x8000 // RFC 6762 QU bit
	defaultBrowseTimeout  = 1800 * time.Millisecond
	mdnsSecondQueryOffset = 600 * time.Millisecond

	// Google Cast capability bitmask (TXT field "ca").
	capVideoOut = 1 << 0
	capAudioOut = 1 << 2
)

// Discoverer finds Chromecast receivers on the LAN via mDNS and static config.
type Discoverer struct {
	StaticDevices []Device
	BrowseTimeout time.Duration
}

// Discover merges configured static devices with live _googlecast._tcp.local mDNS responses.
func (d *Discoverer) Discover(ctx context.Context) ([]Device, error) {
	byID := make(map[string]Device)
	for _, dev := range d.StaticDevices {
		if dev.Port == 0 {
			dev.Port = 8009
		}
		if !dev.HasAudio && !dev.HasVideo {
			dev.HasAudio = true
		}
		dev.IsStatic = true
		byID[dev.ID] = dev
	}

	timeout := d.BrowseTimeout
	if timeout <= 0 {
		timeout = defaultBrowseTimeout
	}
	mdnsDevices, _ := browseMDNS(ctx, timeout)
	for _, dev := range mdnsDevices {
		if _, exists := byID[dev.ID]; !exists {
			byID[dev.ID] = dev
		}
	}

	result := make([]Device, 0, len(byID))
	for _, dev := range byID {
		result = append(result, dev)
	}
	sort.Slice(result, func(i, j int) bool {
		if result[i].Name != result[j].Name {
			return result[i].Name < result[j].Name
		}
		return result[i].ID < result[j].ID
	})
	return result, nil
}

type mdnsSRVInfo struct {
	host string
	port int
}

type mdnsFollowUp struct {
	serviceInstance string
	targetHost      string
}

type mdnsAccumulator struct {
	ptrs      map[string]struct{}
	srvs      map[string]mdnsSRVInfo
	txts      map[string]map[string]string
	ips       map[string]string
	senderIPs map[string]string
	queried   map[string]struct{}
}

func newMDNSAccumulator() *mdnsAccumulator {
	return &mdnsAccumulator{
		ptrs:      make(map[string]struct{}),
		srvs:      make(map[string]mdnsSRVInfo),
		txts:      make(map[string]map[string]string),
		ips:       make(map[string]string),
		senderIPs: make(map[string]string),
		queried:   make(map[string]struct{}),
	}
}

func (a *mdnsAccumulator) ingestPacket(packet []byte, srcIP string) []mdnsFollowUp {
	var p dnsmessage.Parser
	if _, err := p.Start(packet); err != nil {
		return nil
	}
	_ = p.SkipAllQuestions()

	var packetPTRs []string
	var packetSRVs []string
	var packetHosts []string
	normSrcIP := normalizeIPv4String(srcIP)

	parseSections := func(next func() (dnsmessage.ResourceHeader, error)) {
		for {
			hdr, err := next()
			if err != nil {
				return
			}
			name := normalizeDNSName(hdr.Name.String())
			switch hdr.Type {
			case dnsmessage.TypePTR:
				res, err := p.PTRResource()
				if err != nil {
					continue
				}
				target := normalizeDNSName(res.PTR.String())
				if strings.Contains(name, "_googlecast._tcp") && target != "" {
					a.ptrs[target] = struct{}{}
					packetPTRs = append(packetPTRs, target)
					if normSrcIP != "" {
						a.senderIPs[target] = normSrcIP
					}
				}
			case dnsmessage.TypeSRV:
				res, err := p.SRVResource()
				if err != nil {
					continue
				}
				host := normalizeDNSName(res.Target.String())
				a.srvs[name] = mdnsSRVInfo{
					host: host,
					port: int(res.Port),
				}
				if strings.Contains(name, "_googlecast._tcp") {
					packetSRVs = append(packetSRVs, name)
					if host != "" {
						packetHosts = append(packetHosts, host)
					}
					if normSrcIP != "" {
						a.senderIPs[name] = normSrcIP
						if host != "" {
							a.senderIPs[host] = normSrcIP
						}
					}
				}
			case dnsmessage.TypeTXT:
				res, err := p.TXTResource()
				if err != nil {
					continue
				}
				kv := a.txts[name]
				if kv == nil {
					kv = make(map[string]string, len(res.TXT))
					a.txts[name] = kv
				}
				for _, entry := range res.TXT {
					if k, v, ok := strings.Cut(entry, "="); ok {
						kv[k] = v
					}
				}
				if strings.Contains(name, "_googlecast._tcp") && normSrcIP != "" {
					a.senderIPs[name] = normSrcIP
				}
			case dnsmessage.TypeA:
				res, err := p.AResource()
				if err != nil {
					continue
				}
				ip := net.IP(res.A[:])
				a.recordIP(name, ip)
			default:
				_ = p.SkipAnswer()
			}
		}
	}

	// Walk Answer, Authority, Additional sections.
	parseSections(p.AnswerHeader)
	_ = p.SkipAllAuthorities()
	parseSections(p.AdditionalHeader)

	var followUps []mdnsFollowUp
	for _, svc := range packetPTRs {
		_, hasSRV := a.srvs[svc]
		_, hasTXT := a.txts[svc]
		if !hasSRV || !hasTXT {
			key := "svc:" + svc
			if _, seen := a.queried[key]; !seen {
				a.queried[key] = struct{}{}
				followUps = append(followUps, mdnsFollowUp{serviceInstance: svc})
			}
		}
	}
	for _, svc := range packetSRVs {
		srv := a.srvs[svc]
		if srv.host != "" && a.ips[srv.host] == "" {
			key := "host:" + srv.host
			if _, seen := a.queried[key]; !seen {
				a.queried[key] = struct{}{}
				followUps = append(followUps, mdnsFollowUp{targetHost: srv.host})
			}
		}
	}
	for _, host := range packetHosts {
		if host != "" && a.ips[host] == "" {
			key := "host:" + host
			if _, seen := a.queried[key]; !seen {
				a.queried[key] = struct{}{}
				followUps = append(followUps, mdnsFollowUp{targetHost: host})
			}
		}
	}
	return followUps
}

func (a *mdnsAccumulator) recordIP(host string, ip net.IP) {
	v4 := ip.To4()
	if v4 == nil || v4.IsUnspecified() || v4.IsMulticast() {
		return
	}
	existingStr := a.ips[host]
	if existingStr == "" {
		a.ips[host] = v4.String()
		return
	}
	existing := net.ParseIP(existingStr).To4()
	if existing == nil {
		a.ips[host] = v4.String()
		return
	}
	// Prefer routable IPv4 over link-local 169.254.x.x.
	if existing.IsLinkLocalUnicast() && !v4.IsLinkLocalUnicast() {
		a.ips[host] = v4.String()
	}
}

func (a *mdnsAccumulator) devices() []Device {
	byID := make(map[string]Device)
	for svcName, srv := range a.srvs {
		if !strings.Contains(svcName, "_googlecast._tcp") {
			continue
		}
		ip := a.ips[srv.host]
		if ip == "" {
			ip = a.senderIPs[svcName]
		}
		if ip == "" && srv.host != "" {
			ip = a.senderIPs[srv.host]
		}
		if ip == "" {
			continue
		}
		port := srv.port
		if port <= 0 {
			port = 8009
		}
		kv := a.txts[svcName]
		id := kv["id"]
		if id == "" {
			id = fmt.Sprintf("%s:%d", ip, port)
		}
		friendly := kv["fn"]
		if friendly == "" {
			friendly = svcName
		}
		model := kv["md"]
		hasVideo, hasAudio := parseCastCapabilities(kv["ca"])
		byID[id] = Device{
			ID:       id,
			Name:     friendly,
			Model:    model,
			Host:     ip,
			Port:     port,
			HasVideo: hasVideo,
			HasAudio: hasAudio,
		}
	}

	out := make([]Device, 0, len(byID))
	for _, dev := range byID {
		out = append(out, dev)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Name != out[j].Name {
			return out[i].Name < out[j].Name
		}
		return out[i].ID < out[j].ID
	})
	return out
}

// ParseMDNSResponse extracts Cast Device entries from a raw DNS-SD mDNS packet.
func ParseMDNSResponse(packet []byte) []Device {
	acc := newMDNSAccumulator()
	acc.ingestPacket(packet, "")
	return acc.devices()
}

func normalizeDNSName(raw string) string {
	return strings.TrimSuffix(strings.ToLower(strings.TrimSpace(raw)), ".")
}

func normalizeIPv4String(raw string) string {
	if raw == "" {
		return ""
	}
	ip := net.ParseIP(raw).To4()
	if ip == nil || ip.IsUnspecified() || ip.IsMulticast() {
		return ""
	}
	return ip.String()
}

func parseCastCapabilities(raw string) (hasVideo, hasAudio bool) {
	if raw == "" {
		return false, true
	}
	val, err := strconv.Atoi(raw)
	if err != nil {
		return false, true
	}
	hasVideo = (val & capVideoOut) != 0
	hasAudio = (val&capAudioOut) != 0 || hasVideo
	return hasVideo, hasAudio
}

func buildPTRQuery(unicastResponse bool) ([]byte, error) {
	qName, err := dnsmessage.NewName(mdnsServiceName)
	if err != nil {
		return nil, err
	}
	qClass := dnsmessage.ClassINET
	if unicastResponse {
		qClass |= mdnsUnicastResponse
	}
	query := dnsmessage.Message{
		Header: dnsmessage.Header{RecursionDesired: false},
		Questions: []dnsmessage.Question{
			{
				Name:  qName,
				Type:  dnsmessage.TypePTR,
				Class: qClass,
			},
		},
	}
	return query.Pack()
}

func buildFollowUpQuery(fu mdnsFollowUp) ([]byte, error) {
	var questions []dnsmessage.Question
	if fu.serviceInstance != "" {
		name, err := dnsmessage.NewName(strings.TrimSuffix(fu.serviceInstance, ".") + ".")
		if err != nil {
			return nil, err
		}
		questions = append(questions,
			dnsmessage.Question{Name: name, Type: dnsmessage.TypeSRV, Class: dnsmessage.ClassINET | mdnsUnicastResponse},
			dnsmessage.Question{Name: name, Type: dnsmessage.TypeTXT, Class: dnsmessage.ClassINET | mdnsUnicastResponse},
		)
	}
	if fu.targetHost != "" {
		name, err := dnsmessage.NewName(strings.TrimSuffix(fu.targetHost, ".") + ".")
		if err != nil {
			return nil, err
		}
		questions = append(questions,
			dnsmessage.Question{Name: name, Type: dnsmessage.TypeA, Class: dnsmessage.ClassINET | mdnsUnicastResponse},
		)
	}
	if len(questions) == 0 {
		return nil, nil
	}
	msg := dnsmessage.Message{
		Header:    dnsmessage.Header{RecursionDesired: false},
		Questions: questions,
	}
	return msg.Pack()
}

func activeMulticastIPv4Interfaces() []net.Interface {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	var active []net.Interface
	for _, iface := range ifaces {
		if (iface.Flags&net.FlagUp) == 0 ||
			(iface.Flags&net.FlagLoopback) != 0 ||
			(iface.Flags&net.FlagMulticast) == 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		hasIPv4 := false
		for _, addr := range addrs {
			if ipNet, ok := addr.(*net.IPNet); ok && ipNet.IP.To4() != nil {
				hasIPv4 = true
				break
			}
		}
		if hasIPv4 {
			active = append(active, iface)
		}
	}
	return active
}

func sendQueryAcrossInterfaces(conn *net.UDPConn, pconn *ipv4.PacketConn, dst *net.UDPAddr, ifaces []net.Interface, packets [][]byte) {
	sent := false
	for i := range ifaces {
		if err := pconn.SetMulticastInterface(&ifaces[i]); err != nil {
			continue
		}
		for _, pkt := range packets {
			if _, err := conn.WriteToUDP(pkt, dst); err == nil {
				sent = true
			}
		}
	}
	if !sent {
		for _, pkt := range packets {
			_, _ = conn.WriteToUDP(pkt, dst)
		}
	}
}

func browseMDNS(ctx context.Context, timeout time.Duration) ([]Device, error) {
	quPacket, err := buildPTRQuery(true)
	if err != nil {
		return nil, err
	}
	qmPacket, err := buildPTRQuery(false)
	if err != nil {
		return nil, err
	}
	queryPackets := [][]byte{quPacket, qmPacket}

	conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4zero, Port: 0})
	if err != nil {
		return nil, err
	}
	defer conn.Close()

	pconn := ipv4.NewPacketConn(conn)
	_ = pconn.SetMulticastTTL(2)

	dst := &net.UDPAddr{IP: net.ParseIP(mdnsMulticastIP), Port: mdnsPort}
	ifaces := activeMulticastIPv4Interfaces()

	// Best-effort multicast listeners on 224.0.0.251:5353 for QM responses.
	var mcastConns []*net.UDPConn
	mcastAddr := &net.UDPAddr{IP: net.ParseIP(mdnsMulticastIP), Port: mdnsPort}
	for i := range ifaces {
		iface := ifaces[i]
		mc, mErr := net.ListenMulticastUDP("udp4", &iface, mcastAddr)
		if mErr == nil {
			mcastConns = append(mcastConns, mc)
		}
	}
	if len(mcastConns) == 0 {
		if mc, mErr := net.ListenMulticastUDP("udp4", nil, mcastAddr); mErr == nil {
			mcastConns = append(mcastConns, mc)
		}
	}
	defer func() {
		for _, mc := range mcastConns {
			_ = mc.Close()
		}
	}()

	deadline := time.Now().Add(timeout)
	if ctxDeadline, ok := ctx.Deadline(); ok && ctxDeadline.Before(deadline) {
		deadline = ctxDeadline
	}

	_ = conn.SetReadDeadline(deadline)
	for _, mc := range mcastConns {
		_ = mc.SetReadDeadline(deadline)
	}

	sendQueryAcrossInterfaces(conn, pconn, dst, ifaces, queryPackets)

	type rawPacket struct {
		data  []byte
		srcIP string
		src   *net.UDPAddr
	}
	pktCh := make(chan rawPacket, 64)
	var wg sync.WaitGroup
	readSocket := func(c *net.UDPConn) {
		defer wg.Done()
		buf := make([]byte, 8192)
		for {
			n, addr, rErr := c.ReadFromUDP(buf)
			if rErr != nil {
				return
			}
			cp := make([]byte, n)
			copy(cp, buf[:n])
			var srcIP string
			var addrCopy *net.UDPAddr
			if addr != nil {
				srcIP = addr.IP.String()
				addrCopy = &net.UDPAddr{IP: append(net.IP(nil), addr.IP...), Port: addr.Port, Zone: addr.Zone}
			}
			select {
			case pktCh <- rawPacket{data: cp, srcIP: srcIP, src: addrCopy}:
			default:
			}
		}
	}

	wg.Add(1)
	go readSocket(conn)
	for _, mc := range mcastConns {
		wg.Add(1)
		go readSocket(mc)
	}

	acc := newMDNSAccumulator()
	remaining := time.Until(deadline)
	timer := time.NewTimer(remaining)
	defer timer.Stop()

	var pulseTimer *time.Timer
	var pulseC <-chan time.Time
	if remaining > mdnsSecondQueryOffset+150*time.Millisecond {
		pulseTimer = time.NewTimer(mdnsSecondQueryOffset)
		pulseC = pulseTimer.C
		defer pulseTimer.Stop()
	}

loop:
	for {
		select {
		case <-ctx.Done():
			break loop
		case <-timer.C:
			break loop
		case <-pulseC:
			pulseC = nil
			sendQueryAcrossInterfaces(conn, pconn, dst, ifaces, queryPackets)
		case pkt := <-pktCh:
			followUps := acc.ingestPacket(pkt.data, pkt.srcIP)
			for _, fu := range followUps {
				qBytes, qErr := buildFollowUpQuery(fu)
				if qErr != nil || len(qBytes) == 0 {
					continue
				}
				sendQueryAcrossInterfaces(conn, pconn, dst, ifaces, [][]byte{qBytes})
				if pkt.src != nil && pkt.src.Port > 0 && pkt.src.IP != nil && !pkt.src.IP.IsMulticast() {
					_, _ = conn.WriteToUDP(qBytes, pkt.src)
				}
			}
		}
	}

	_ = conn.Close()
	for _, mc := range mcastConns {
		_ = mc.Close()
	}
	wg.Wait()

	return acc.devices(), nil
}
