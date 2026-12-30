package main

import (
	"net"
	"net/netip"
	"strings"

	"github.com/metacubex/mihomo/common/yaml"
	"github.com/metacubex/mihomo/config"
	Cst "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/dns"
)

// A country mismatch on a proxy's own address is normal. For profiles
// with GeoIP fallback, isolate node lookups from that circular dependency.
// Configure the parsed DNS only: never edit the subscription or its normal resolver.
func autoNodeDNS(d *config.DNS, raw config.RawDNS) {
	if d == nil || !d.Enable || !raw.FallbackFilter.GeoIP || len(d.Fallback) == 0 ||
		raw.RespectRules || len(d.ProxyServerNameserver) != 0 || len(d.ProxyServerPolicy) != 0 {
		return
	}
	var upstream []dns.NameServer
	for _, ns := range d.NameServer {
		if ns.ProxyName != "" || ns.ProxyAdapter != nil || ns.Net == "rcode" {
			return
		}
		if ns.Net == "tls" || ns.Net == "quic" || (ns.Net == "https" && strings.HasPrefix(ns.Addr, "https://")) {
			upstream = append(upstream, ns)
		}
	}
	if len(upstream) == 0 {
		return
	}
	d.ProxyServerNameserver = upstream
	// Match mihomo's ordering: named policies first, then fallback-only domains.
	d.ProxyServerPolicy = append([]dns.Policy(nil), d.NameServerPolicy...)
	for _, matcher := range d.FallbackDomainFilter {
		d.ProxyServerPolicy = append(d.ProxyServerPolicy, dns.Policy{Matcher: matcher, NameServers: d.Fallback})
	}
}

// Check the source before mihomo fills absent DNS fields with defaults.
func profileHasDNS(src []byte) (bool, error) {
	var profile struct {
		DNS map[string]any `yaml:"dns"`
	}
	if err := yaml.Unmarshal(src, &profile); err != nil {
		return false, err
	}
	return len(profile.DNS) > 0, nil
}

type dnsOverrides struct {
	OneClickDNS          bool   `json:"oneClickDns"`
	ProxyNameserver      string `json:"dnsProxyNameserver"`
	DnsEnable            string `json:"dnsEnable"`
	DnsPreferH3          string `json:"dnsPreferH3"`
	DnsListen            string `json:"dnsListen"`
	DnsIpv6              string `json:"dnsIpv6"`
	DnsUseHosts          string `json:"dnsUseHosts"`
	DnsEnhancedMode      string `json:"dnsEnhancedMode"`
	AppendSystemDns      bool   `json:"appendSystemDns"`
	DnsNameserver        string `json:"dnsNameserver"`
	DnsFallback          string `json:"dnsFallback"`
	DnsDefaultNameserver string `json:"dnsDefaultNameserver"`
	FakeIpFilter         string `json:"fakeIpFilter"`
	FakeIpFilterMode     string `json:"fakeIpFilterMode"`
	DnsFallbackGeoip     string `json:"dnsFallbackGeoip"`
	DnsFallbackGeoipCode string `json:"dnsFallbackGeoipCode"`
	DnsFallbackDomain    string `json:"dnsFallbackDomain"`
	DnsFallbackIpcidr    string `json:"dnsFallbackIpcidr"`
}

func splitCSV(s string) []string {
	if strings.TrimSpace(s) == "" {
		return nil
	}
	parts := strings.Split(s, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		t := strings.TrimSpace(p)
		if t != "" {
			out = append(out, t)
		}
	}
	return out
}

// Work on the freshly parsed profile only. Explicit user fields below win
// over the preset, and turning the preset off restores profile policies.
func (ov dnsOverrides) applyDNS(d *config.RawDNS, systemDNS []string) {
	if ov.OneClickDNS {
		d.Enable = true
		d.RespectRules = false
		d.PreferH3 = false
		// Preserve bootstrap servers needed by profile-specific DoH endpoints.
		if len(d.DefaultNameserver) == 0 || ((d.NameServerPolicy == nil || d.NameServerPolicy.Len() == 0) &&
			(d.ProxyServerNameserverPolicy == nil || d.ProxyServerNameserverPolicy.Len() == 0) && len(d.ProxyServerNameserver) == 0) {
			d.DefaultNameserver = []string{"223.5.5.5", "119.29.29.29"}
		}
		d.NameServer = []string{"https://doh.pub/dns-query", "https://dns.alidns.com/dns-query"}
		if len(d.ProxyServerNameserver) == 0 {
			// Mihomo uses a separate policy table for a dedicated node resolver.
			// Inherit the rules that applied before enabling the preset.
			if d.ProxyServerNameserverPolicy == nil || d.ProxyServerNameserverPolicy.Len() == 0 {
				d.ProxyServerNameserverPolicy = d.NameServerPolicy
			}
			d.ProxyServerNameserver = append(append([]string(nil), d.NameServer...), "tls://223.5.5.5")
		}
		d.DirectNameServer = nil
		d.DirectNameServerFollowPolicy = false
		d.Fallback = nil
		d.FallbackFilter = config.RawFallbackFilter{GeoIP: true, GeoIPCode: "CN"}
	}
	if ns := splitCSV(ov.ProxyNameserver); len(ns) > 0 {
		d.ProxyServerNameserver = ns
		d.ProxyServerNameserverPolicy = nil
	}
	if ov.DnsEnable == "true" {
		d.Enable = true
	} else if ov.DnsEnable == "false" {
		d.Enable = false
	}
	if ov.DnsPreferH3 == "true" {
		d.PreferH3 = true
	} else if ov.DnsPreferH3 == "false" {
		d.PreferH3 = false
	}
	if strings.TrimSpace(ov.DnsListen) != "" {
		d.Listen = strings.TrimSpace(ov.DnsListen)
	}
	if ov.DnsIpv6 == "true" {
		d.IPv6 = true
	} else if ov.DnsIpv6 == "false" {
		d.IPv6 = false
	}
	if ov.DnsUseHosts == "true" {
		d.UseHosts = true
	} else if ov.DnsUseHosts == "false" {
		d.UseHosts = false
	}
	if ov.DnsEnhancedMode != "" && ov.DnsEnhancedMode != "default" {
		if dm, ok := Cst.DNSModeMapping[strings.ToLower(ov.DnsEnhancedMode)]; ok {
			d.EnhancedMode = dm
		}
	}
	if ns := splitCSV(ov.DnsNameserver); len(ns) > 0 {
		d.NameServer = ns
	}
	if fb := splitCSV(ov.DnsFallback); len(fb) > 0 {
		d.Fallback = fb
	}
	if dns := splitCSV(ov.DnsDefaultNameserver); len(dns) > 0 {
		d.DefaultNameserver = dns
	}
	if ff := splitCSV(ov.FakeIpFilter); len(ff) > 0 {
		d.FakeIPFilter = ff
	}
	if ov.FakeIpFilterMode != "" && ov.FakeIpFilterMode != "default" {
		if fm, ok := Cst.FilterModeMapping[strings.ToLower(ov.FakeIpFilterMode)]; ok {
			d.FakeIPFilterMode = fm
		}
	}
	if ov.DnsFallbackGeoip == "true" {
		d.FallbackFilter.GeoIP = true
	} else if ov.DnsFallbackGeoip == "false" {
		d.FallbackFilter.GeoIP = false
	}
	if strings.TrimSpace(ov.DnsFallbackGeoipCode) != "" {
		d.FallbackFilter.GeoIPCode = strings.TrimSpace(ov.DnsFallbackGeoipCode)
	}
	if fd := splitCSV(ov.DnsFallbackDomain); len(fd) > 0 {
		d.FallbackFilter.Domain = fd
	}
	if fi := splitCSV(ov.DnsFallbackIpcidr); len(fi) > 0 {
		d.FallbackFilter.IPCIDR = fi
	}
	if ov.AppendSystemDns {
		seen := make(map[string]bool)
		for _, ns := range d.NameServer {
			seen[strings.TrimPrefix(ns, "udp://")] = true
		}
		for _, addr := range systemDNS {
			ip, err := netip.ParseAddr(strings.TrimSpace(addr))
			if err != nil {
				continue
			}
			ip = ip.Unmap()
			if !ip.IsGlobalUnicast() || ip.String() == "172.19.0.2" || ip.String() == "fdfe:dcba:9876::2" {
				continue
			}
			name := ip.String()
			if !seen[name] && !seen[net.JoinHostPort(name, "53")] {
				d.NameServer = append(d.NameServer, name)
				seen[name] = true
			}
		}
	}
}

// Inspect declared constraints only. Never resolve hosts or initialize providers.
func profileHints(src []byte) string {
	return profileHintsWithOverrides(src, dnsOverrides{})
}

type hintNode struct {
	Name      string `yaml:"name"`
	Type      string `yaml:"type"`
	Server    string `yaml:"server"`
	IP        string `yaml:"ip-version"`
	Interface string `yaml:"interface-name"`
	UDP       *bool  `yaml:"udp"`
	SkipCert  bool   `yaml:"skip-cert-verify"`
}

func profileHintsWithOverrides(src []byte, ov dnsOverrides) string {
	var p struct {
		Proxies   []hintNode `yaml:"proxies"`
		Providers map[string]struct {
			Type     string     `yaml:"type"`
			Payload  []hintNode `yaml:"payload"`
			Override hintNode   `yaml:"override"`
		} `yaml:"proxy-providers"`
		Groups []struct {
			DisableUDP bool   `yaml:"disable-udp"`
			Interface  string `yaml:"interface-name"`
		} `yaml:"proxy-groups"`
		Interface string         `yaml:"interface-name"`
		Tun       map[string]any `yaml:"tun"`
		Rules     []string       `yaml:"rules"`
		DNS       struct {
			Enable  bool           `yaml:"enable"`
			IPv6    *bool          `yaml:"ipv6"`
			Respect bool           `yaml:"respect-rules"`
			Node    []string       `yaml:"proxy-server-nameserver"`
			Policy  map[string]any `yaml:"proxy-server-nameserver-policy"`
		} `yaml:"dns"`
	}
	if len(src) == 0 || yaml.Unmarshal(src, &p) != nil {
		return ""
	}
	literal, requires, labelled, domains := false, false, false, false
	udpOff, skipCert, external := false, false, false
	bound := p.Interface != ""
	count := 0
	inspect := func(node hintNode) {
		switch strings.ToLower(node.Type) {
		case "direct", "reject", "reject-drop", "dns", "pass":
			return
		}
		if node.Type == "" && node.Server == "" {
			return
		}
		count++
		udpOff = udpOff || node.UDP != nil && !*node.UDP
		skipCert = skipCert || node.SkipCert
		bound = bound || node.Interface != ""
		ip, err := netip.ParseAddr(strings.Trim(node.Server, "[]"))
		bound = bound || ip.Unmap().IsPrivate() || ip.IsLoopback() || ip.IsLinkLocalUnicast()
		if err == nil && ip.Unmap().Is6() {
			literal = true
		}
		if err != nil && node.Server != "" {
			domains = true
			requires = requires || strings.EqualFold(node.IP, "ipv6")
			labelled = labelled || strings.Contains(strings.ToLower(node.Name), "ipv6")
		}
	}
	for _, node := range p.Proxies {
		inspect(node)
	}
	for _, provider := range p.Providers {
		external = external || !strings.EqualFold(provider.Type, "inline")
		for _, node := range provider.Payload {
			inspect(node)
		}
		o := provider.Override
		udpOff = udpOff || o.UDP != nil && !*o.UDP
		skipCert = skipCert || o.SkipCert
		bound = bound || o.Interface != ""
	}
	for _, group := range p.Groups {
		udpOff = udpOff || group.DisableUDP
		bound = bound || group.Interface != ""
	}
	customRoute := false
	for _, key := range []string{"route-address", "route-exclude-address", "route-address-set", "route-exclude-address-set",
		"inet4-route-address", "inet6-route-address", "inet4-route-exclude-address", "inet6-route-exclude-address"} {
		if routes, ok := p.Tun[key].([]any); ok && len(routes) > 0 {
			customRoute = true
		}
	}
	hints := []string{}
	if literal || requires {
		hints = append(hints, "needsV6")
	}
	dnsEnabled := ov.DnsEnable == "true" || (ov.DnsEnable != "false" && (p.DNS.Enable || ov.OneClickDNS))
	if dnsEnabled && ov.DnsIpv6 != "true" && p.DNS.IPv6 != nil && !*p.DNS.IPv6 && (requires || labelled) {
		hints = append(hints, "dnsV6")
	}
	if domains && dnsEnabled && p.DNS.Respect && !ov.OneClickDNS && len(splitCSV(ov.ProxyNameserver)) == 0 &&
		len(p.DNS.Node) == 0 && len(p.DNS.Policy) == 0 {
		hints = append(hints, "dnsLoop")
	}
	if ov.DnsEnable == "false" && (p.DNS.Enable || ov.OneClickDNS) ||
		dnsEnabled && ov.DnsIpv6 == "false" && (requires || labelled || p.DNS.IPv6 != nil && *p.DNS.IPv6) {
		hints = append(hints, "dnsOverride")
	}
	if !external && count == 0 {
		hints = append(hints, "noNodes")
	}
	if udpOff {
		hints = append(hints, "udpOff")
	}
	if skipCert {
		hints = append(hints, "skipCert")
	}
	if customRoute {
		hints = append(hints, "customRoute")
	}
	if bound {
		hints = append(hints, "boundNetwork")
	}
	if count >= 500 || len(p.Rules) >= 10000 {
		hints = append(hints, "largeProfile")
	}
	return strings.Join(hints, ",")
}
