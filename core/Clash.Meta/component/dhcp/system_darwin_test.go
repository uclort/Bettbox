//go:build darwin

package dhcp

import (
	"net/netip"
	"slices"
	"testing"
)

func TestParseDHCPPacketDNS(t *testing.T) {
	output := `op = BOOTREPLY
yiaddr = 10.47.12.3
options:
Options count is 9
dhcp_message_type (uint8): ACK 0x5
server_identifier (ip): 10.53.192.250
router (ip_mult): {10.47.12.1}
domain_name_server (ip_mult): {10.255.18.3, 10.255.18.4, 10.255.18.3}
end (none):
`

	want := []netip.Addr{netip.MustParseAddr("10.255.18.3"), netip.MustParseAddr("10.255.18.4")}
	if got := parseDHCPPacketDNS(output); !slices.Equal(got, want) {
		t.Fatalf("DHCP DNS 不匹配：got %v, want %v", got, want)
	}

	if got := parseDHCPPacketDNS("op = BOOTREPLY\nrouter (ip_mult): {10.47.12.1}\n"); len(got) != 0 {
		t.Fatalf("没有 DNS 选项时应返回空：got %v", got)
	}
}

func TestParseScopedDNS(t *testing.T) {
	output := `DNS configuration

resolver #1
  nameserver[0] : 223.5.5.5
  if_index : 12 (en0)
  flags    : Scoped, Request A records

resolver #2
  nameserver[0] : 10.255.18.3
  nameserver[1] : 10.255.18.4
  if_index : 10 (en5)
  flags    : Scoped, Request A records
`

	want := []netip.Addr{netip.MustParseAddr("10.255.18.3"), netip.MustParseAddr("10.255.18.4")}
	if got := parseScopedDNS(output, 10); !slices.Equal(got, want) {
		t.Fatalf("接口 DNS 不匹配：got %v, want %v", got, want)
	}
}
