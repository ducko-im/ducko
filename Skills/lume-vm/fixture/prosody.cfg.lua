-- Prosody config of the VM test fixture. fixture-guest.sh deploys it to /Users/lume/fixture/etc, and the
-- fixture's LaunchDaemon runs Prosody with it. Every value here is fixture-only and valid only inside the VM.

local fixture = "/Users/lume/fixture"

-- Read at every start, since the address comes from DHCP. Without one Prosody ends, and launchd starts it again.
local function relay_address()
	local command = Lua.assert(Lua.io.popen("/bin/zsh " .. fixture .. "/etc/relay.sh address"));
	local address = command:read("l");
	command:close();
	return Lua.assert(address, "the guest has no network address for the TURN relay");
end

admins = { }
plugin_paths = { fixture .. "/modules-enabled" }
data_path = fixture .. "/data/prosody"
pidfile = fixture .. "/data/prosody/prosody.pid"

modules_enabled = {
	"roster";
	"saslauth";
	"tls";
	"disco";
	"ping";
	"time";
	"version";
	"uptime";
	"admin_shell"; -- prosodyctl shell, which the fixture's seed and storage check run through

	"carbons";
	"pep";
	"private";
	"bookmarks";
	"blocklist";
	"vcard4";
	"vcard_legacy";
	"smacks";
	"csi_simple";
	"mam";
	"register";
	"server_contact_info";
	"turn_external";

	-- Community modules
	"sasl2";
	"sasl2_bind2";
	"sasl2_sm";
	"http_oauth2";

	"http";
	"proxy65";
}

-- The test accounts talk only to each other.
modules_disabled = { "s2s" }

authentication = "internal_hashed"
storage = "internal"

allow_registration = false
c2s_require_encryption = true
c2s_ports = { 5222 }
c2s_interfaces = { "*" }

default_archive_policy = true
archive_expires_after = "1w"

-- The STUN and TURN server for calls, which turnserver.conf configures with the same secret.
turn_external_host = relay_address()
turn_external_secret = "ducko-fixture-relay-secret"

contact_info = {
	admin = { "xmpp:admin@ducko.test" };
}

log = {
	{ levels = { min = "info" }, to = "file", filename = fixture .. "/logs/prosody.log" };
}

-- One leaf covers every fixture name, and the fixture CA is trusted only inside the VM.
certificates = fixture .. "/tls"
ssl = {
	certificate = fixture .. "/tls/leaf.pem";
	key = fixture .. "/tls/leaf.key";
}
https_certificate = fixture .. "/tls/leaf.pem"
https_key = fixture .. "/tls/leaf.key"
http_ports = { }
https_ports = { 5281 }
https_interfaces = { "*" }

VirtualHost "ducko.test"
	allow_registration = true
	-- mod_http_oauth2 builds its issuer and endpoint URLs from this.
	http_external_url = "https://ducko.test:5281/"
	-- Unset, mod_http_oauth2 serves no registration, authorize or device endpoints.
	oauth2_registration_key = "ducko-fixture-oauth2-registration-key"

Component "conference.ducko.test" "muc"
	modules_enabled = { "muc_mam", "muc_moderation" }

Component "upload.ducko.test" "http_file_share"
	http_external_url = "https://upload.ducko.test:5281/"
	http_file_share_size_limit = 50 * 1024 * 1024
	http_file_share_access = { "ducko.test" }

Component "proxy.ducko.test" "proxy65"
	proxy65_address = "proxy.ducko.test"
	proxy65_acl = { "ducko.test" }

-- Persistent accounts for interop clients on the Mac. The per-run reset never touches this host.
VirtualHost "interop.ducko.test"

Component "conference.interop.ducko.test" "muc"
	modules_enabled = { "muc_mam" }
