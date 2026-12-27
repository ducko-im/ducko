-- Seeds the integration suites' baseline on ducko.test, whose data the reset has just deleted. fixture-guest.sh runs
-- it inside Prosody through `prosodyctl shell`, so it writes through Prosody's own account, roster, PEP and MUC APIs.
-- It returns "seeded", or raises an error naming the step that failed. A XEP-0227 import can't replace it, because
-- `mod_storage_xep0227` reads only `prosody.paths.data`, which Prosody's migrator doesn't set from its own config.
local um = require "prosody.core.usermanager";
local rm = require "prosody.core.rostermanager";
local st = require "prosody.util.stanza";

local etc = "/Users/lume/fixture/etc";
local host = "ducko.test";

local env = dofile(etc .. "/env.lua");

local function account(name)
	local jid, password = env["DUCKO_TEST_" .. name .. "_JID"], env["DUCKO_TEST_" .. name .. "_PASSWORD"];
	return assert(jid and jid:match("^([^@]+)@" .. host:gsub("%p", "%%%0") .. "$"), "no " .. name .. " account on " .. host), password;
end

local users = {};
for _, name in ipairs({ "ALICE", "BOB", "CAROL", "DAVE" }) do
	local user, password = account(name);
	assert(um.create_user(user, password, host), "creating " .. user);
	users[name] = user;
end

-- alice <-> bob and alice <-> carol at subscription=both; dave on no roster. Each roster names the contact by its
-- localpart.
local function befriend(a, b)
	for _, pair in ipairs({ { a, b }, { b, a } }) do
		local owner, contact = pair[1], pair[2];
		local roster = assert(rm.load_roster(owner, host), "loading the roster of " .. owner);
		roster[contact .. "@" .. host] = { subscription = "both", name = contact, groups = {} };
		assert(rm.save_roster(owner, host, roster), "saving the roster of " .. owner);
	end
end
befriend(users.ALICE, users.BOB);
befriend(users.ALICE, users.CAROL);

-- alice's vCard, kept as her PEP vCard 4 node, from which mod_vcard_legacy answers vcard-temp requests. Published
-- with the node defaults mod_vcard_legacy itself uses.
local pep = prosody.hosts[host].modules.pep.get_pep_service(users.ALICE);
local vcard = st.stanza("item", { xmlns = "http://jabber.org/protocol/pubsub", id = "current" })
	:tag("vcard", { xmlns = "urn:ietf:params:xml:ns:vcard-4.0" })
		:tag("fn"):text_tag("text", "Alice Fixture"):up()
		:tag("nickname"):text_tag("text", "alice"):up();
assert(pep:publish("urn:xmpp:vcard4", true, "current", vcard, { access_model = "open"; _defaults_only = true }),
	"publishing the vCard of " .. users.ALICE);

local room_jid, room_name = env.DUCKO_TEST_PUBLIC_ROOM, env.DUCKO_TEST_PUBLIC_ROOM_NAME;
local muc = prosody.hosts[assert(room_jid, "no public room"):match("@(.+)$")].modules.muc;
local room = assert(muc.create_room(room_jid), "creating " .. room_jid);
room:set_name(room_name);
room:set_public(true);
room:set_persistent(true);
room:save(true);

return "seeded";
