-- Sample plugin: type an arithmetic expression such as 12*3 or (2+3)^2/5.
-- Enter copies the result. Supports + - * / % ^, parentheses and unary minus.

local function tokenize(s)
	local tokens, i = {}, 1
	while i <= #s do
		local c = s:sub(i, i)
		if c:match("%s") then
			i += 1
		elseif c:match("[%d%.]") then
			local num = s:match("^[%d%.]+", i)
			local v = tonumber(num)
			if not v then return nil end
			table.insert(tokens, v)
			i += #num
		elseif c:match("[%+%-%*/%%%^%(%)]") then
			table.insert(tokens, c)
			i += 1
		else
			return nil
		end
	end
	return tokens
end

local function evaluate(tokens)
	local pos = 1
	local expr

	local function atom()
		local t = tokens[pos]
		if type(t) == "number" then
			pos += 1
			return t
		elseif t == "(" then
			pos += 1
			local v = expr()
			if tokens[pos] ~= ")" then error("missing )") end
			pos += 1
			return v
		elseif t == "-" then
			pos += 1
			return -atom()
		end
		error("unexpected token")
	end

	local function power()
		local base = atom()
		if tokens[pos] == "^" then
			pos += 1
			return base ^ power()
		end
		return base
	end

	local function term()
		local v = power()
		while tokens[pos] == "*" or tokens[pos] == "/" or tokens[pos] == "%" do
			local op = tokens[pos]
			pos += 1
			local r = power()
			if op == "*" then v = v * r
			elseif op == "/" then v = v / r
			else v = v % r end
		end
		return v
	end

	expr = function()
		local v = term()
		while tokens[pos] == "+" or tokens[pos] == "-" do
			local op = tokens[pos]
			pos += 1
			local r = term()
			if op == "+" then v = v + r else v = v - r end
		end
		return v
	end

	local v = expr()
	if pos <= #tokens then error("trailing input") end
	return v
end

local function format(v)
	if v ~= v or v == math.huge or v == -math.huge then return nil end
	if v == math.floor(v) and math.abs(v) < 1e15 then
		return string.format("%.0f", v)
	end
	return string.format("%.10g", v)
end

return {
	query = function(q)
		if not q:match("%d") or not q:match("[%+%-%*/%%%^]") then return {} end
		local tokens = tokenize(q)
		if not tokens then return {} end
		local ok, v = pcall(evaluate, tokens)
		if not ok then return {} end
		local text = format(v)
		if not text then return {} end
		return { { title = "= " .. text, subtitle = q, action = { kind = "copy", text = text } } }
	end,
}
