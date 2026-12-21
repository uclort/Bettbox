package config

import (
	"reflect"
	"testing"
)

func TestDefaultDNSBootstrapIncludesHTTPSWithIPAddress(t *testing.T) {
	raw, err := UnmarshalRawConfig([]byte("dns:\n  enable: true\n  nameserver: [https://dns.alidns.com/dns-query]\n"))
	if err != nil {
		t.Fatal(err)
	}
	dns, err := parseDNS(raw, nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, server := range dns.DefaultNameserver {
		if server.Net == "https" && server.Addr == "https://223.5.5.5:443/dns-query" {
			return
		}
	}
	t.Fatalf("默认引导 DNS 缺少无需域名解析的 HTTPS 通道：%v", dns.DefaultNameserver)
}

func TestExplicitDNSBootstrapIsPreserved(t *testing.T) {
	raw, err := UnmarshalRawConfig([]byte("dns:\n  default-nameserver: [10.0.0.53]\n"))
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(raw.DNS.DefaultNameserver, []string{"10.0.0.53"}) {
		t.Fatalf("不应覆盖用户显式配置的引导 DNS：%v", raw.DNS.DefaultNameserver)
	}
	parsed, err := parseDNS(raw, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(parsed.DefaultNameserver) != 1 || parsed.DefaultNameserver[0].Net != "" || parsed.DefaultNameserver[0].Addr != "10.0.0.53:53" {
		t.Fatalf("内网引导 DNS 不应追加公网 HTTPS 通道：%+v", parsed.DefaultNameserver)
	}
}

func TestExplicitPublicUDPBootstrapAppendsHTTPS(t *testing.T) {
	raw, err := UnmarshalRawConfig([]byte("dns:\n  default-nameserver: [223.5.5.5, 119.29.29.29]\n"))
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(raw.DNS.DefaultNameserver, []string{"223.5.5.5", "119.29.29.29"}) {
		t.Fatalf("不应改写原始显式引导 DNS：%v", raw.DNS.DefaultNameserver)
	}
	parsed, err := parseDNS(raw, nil)
	if err != nil {
		t.Fatal(err)
	}
	hasHTTPS := map[string]bool{}
	for _, ns := range parsed.DefaultNameserver {
		if ns.Net == "https" {
			hasHTTPS[ns.Addr] = true
		}
	}
	for _, want := range []string{"https://223.5.5.5:443/dns-query", "https://1.12.12.12:443/dns-query"} {
		if !hasHTTPS[want] {
			t.Fatalf("公网明文 UDP 引导 DNS 缺少纯 IP HTTPS 回退 %s：%+v", want, parsed.DefaultNameserver)
		}
	}
}

func TestExplicitNonUDPBootstrapNotExtended(t *testing.T) {
	raw, err := UnmarshalRawConfig([]byte("dns:\n  default-nameserver: [223.5.5.5, tls://223.5.5.5:853]\n"))
	if err != nil {
		t.Fatal(err)
	}
	parsed, err := parseDNS(raw, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(parsed.DefaultNameserver) != 2 {
		t.Fatalf("已有非 UDP 引导通道时不应追加回退：%+v", parsed.DefaultNameserver)
	}
}
