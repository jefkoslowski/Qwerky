-- Sample plugin: type ":" and a name, such as :heart or :thumbs. Enter copies the emoji.

local EMOJI = {
	{ "smile", "😄" }, { "grin", "😁" }, { "joy", "😂" }, { "wink", "😉" }, { "heart_eyes", "😍" },
	{ "thinking", "🤔" }, { "cry", "😢" }, { "sunglasses", "😎" }, { "party", "🥳" }, { "clap", "👏" },
	{ "thumbs_up", "👍" }, { "thumbs_down", "👎" }, { "wave", "👋" }, { "pray", "🙏" }, { "muscle", "💪" },
	{ "heart", "❤️" }, { "broken_heart", "💔" }, { "fire", "🔥" }, { "star", "⭐" }, { "sparkles", "✨" },
	{ "rocket", "🚀" }, { "check", "✅" }, { "cross", "❌" }, { "warning", "⚠️" }, { "eyes", "👀" },
	{ "100", "💯" }, { "tada", "🎉" }, { "bulb", "💡" }, { "coffee", "☕" }, { "pizza", "🍕" },
	{ "sun", "☀️" }, { "moon", "🌙" }, { "rainbow", "🌈" }, { "cat", "🐱" }, { "dog", "🐶" },
	{ "apple", "🍎" }, { "bug", "🐛" }, { "lock", "🔒" }, { "key", "🔑" }, { "mail", "📧" },
}

return {
	query = function(q)
		local name = q:match("^:([%w_]+)$")
		if not name then return {} end
		name = name:lower()
		-- Exact names first, then prefixes, then names that merely contain the text.
		local tiers = { {}, {}, {} }
		for _, e in ipairs(EMOJI) do
			local at = e[1]:find(name, 1, true)
			if e[1] == name then table.insert(tiers[1], e)
			elseif at == 1 then table.insert(tiers[2], e)
			elseif at then table.insert(tiers[3], e) end
		end
		local out = {}
		for _, tier in ipairs(tiers) do
			for _, e in ipairs(tier) do
				if #out < 9 then
					table.insert(out, { title = e[2] .. "  " .. e[1], action = { kind = "copy", text = e[2] } })
				end
			end
		end
		return out
	end,
}
