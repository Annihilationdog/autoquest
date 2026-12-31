-- Auto-quest by walking, with a menu. Every switch is off until you turn it on in the Auto tab.
-- P = start/stop, RightShift = show/hide the menu (both can be changed in Settings). Re-run the file to reload it.
-- Load it with: loadstring(game:HttpGet("https://raw.githubusercontent.com/Annihilationdog/autoquest/main/autoquest.luau"))()
if not game:IsLoaded() then game.Loaded:Wait() end
if setthreadidentity then setthreadidentity(2) end -- the game's own modules only open at this level
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local PFS = game:GetService("PathfindingService")
local UIS = game:GetService("UserInputService")
local Http = game:GetService("HttpService")
local lp = Players.LocalPlayer

local env = getgenv()
if env.AutoQuest then
	env.AutoQuest.running, env.AutoQuest.alive = false, false
	if env.AutoQuest.gui then env.AutoQuest.gui:Destroy() end
	if env.AutoQuest.line then env.AutoQuest.line:Destroy() end
end
env.AutoQuestSkips = env.AutoQuestSkips or {}

local S = {
	alive = true, running = false, working = false, replan = false,
	status = "ready", plan = {}, doing = {}, quests = {}, log = {},
	trips = 0, stickers = 0, turnedIn = {}, dispensed = {}, bought = {}, hatched = 0, kills = 0, used = 0, honey = 0, active = 0, skips = env.AutoQuestSkips,
}
env.AutoQuest = S

---------------------------------------------------------------- settings
local FILE = "autoquest_settings.json"
local BEHAVIOUR = { -- what the script does. Every switch starts off.
	farm = false, turnIn = false, acceptNew = false, dispensers = false, tokens = false,
	buyGear = false, buyEggs = false, hatch = false, hatchSpecial = false, feed = false, questItems = false, jelly = false,
	chase = false, lookAhead = false, stickers = false,
	mobs = {}, items = {}, off = {},
	mode = "most", field = "", bag = 100, retreat = 40, itemEvery = 60, itemKeep = 0,
}
local LOOK = { showPath = false, accent = "F5F5F5", lineColor = "F5B731", lineWidth = 45, size = 100, glass = 0 }
local cfg = {
	version = 2, pos = {}, pill = {}, config = "",
	hook = "", noteQuests = false, noteBuys = false, noteTrouble = false, report = 0, -- Discord
	keys = { toggle = "P", menu = "RightShift", home = "", skip = "", path = "" },
}
local function copy(v)
	if type(v) ~= "table" then return v end
	local o = {}
	for k, x in pairs(v) do o[k] = copy(x) end
	return o
end
for k, v in pairs(BEHAVIOUR) do cfg[k] = copy(v) end
for k, v in pairs(LOOK) do cfg[k] = v end
local defaultKeys = table.clone(cfg.keys)
pcall(function()
	if isfile(FILE) then
		local saved = Http:JSONDecode(readfile(FILE))
		local old = saved.version ~= cfg.version
		for k, v in pairs(saved) do
			-- Settings from before version 2 had switches on by default: keep only look and keys from those
			local wanted = not old or (LOOK[k] ~= nil and k ~= "showPath") or k == "pos" or k == "keys"
			if wanted and k ~= "version" and type(v) == type(cfg[k]) then cfg[k] = v end
		end
	end
end)
for k, v in pairs(defaultKeys) do if type(cfg.keys[k]) ~= "string" then cfg.keys[k] = v end end
S.cfg = cfg
local function save() pcall(function() writefile(FILE, Http:JSONEncode(cfg)) end) end

---------------------------------------------------------------- helpers
local Quests = require(RS.Quests)
local Stats = require(RS.ClientStatCache)
local Collect = require(RS.Collectors.LocalCollect)
local HiveAct = require(RS.Activatables.Hives)
local NpcAct = require(RS.Activatables.NPCs)
local ToyAct = require(RS.Activatables.Toys)
local ShopAct = require(RS.Activatables.Shops)
local Packages = require(RS.ItemPackages)
local Events = require(RS.Events)
local EggTypes = require(RS.EggTypes)
local Actives = require(RS.PlayerActives)
local MonsterTypes = require(RS.MonsterTypes)
local BeeStats = require(RS.BeeStats)
local MonsterTools = require(RS.ClientMonsterTools)
local OsTime = require(RS.OsTime)

local TOKENS_PER_TRIP = 12 -- rough guess, only used to rank fields

-- Free things worth walking to. Anything with a cost is refused below as well.
local DISPENSERS = {
	"Wealth Clock", "Honey Dispenser", "Treat Dispenser", "Blueberry Dispenser", "Strawberry Dispenser",
	"Coconut Dispenser", "Glue Dispenser", "Stockings", "Honey Wreath", "Beesmas Feast", "Samovar",
	"Honeyday Candles", "Gingerbread House",
}

local function say(msg)
	S.status = msg
	table.insert(S.log, os.date("%X ") .. msg)
	if #S.log > 40 then table.remove(S.log, 1) end
	print("[AutoQuest] " .. msg)
	if S.tell then S.tell(msg) end
end

local function skip(name, why, seconds)
	S.skips[name] = { why = why, till = os.time() + seconds }
	say(name .. ": " .. why)
end
local function skipped(name)
	local s = S.skips[name]
	if s and os.time() < s.till then return s.why end
	S.skips[name] = nil
end

local function body()
	while S.running do
		local c = lp.Character
		local h, r = c and c:FindFirstChildOfClass("Humanoid"), c and c:FindFirstChild("HumanoidRootPart")
		if h and r and h.Health > 0 then return h, r end
		task.wait(0.5)
	end
end

local function flat(a, b) return Vector2.new(a.X - b.X, a.Z - b.Z).Magnitude end
local function pollen() return lp.CoreStats.Pollen.Value end
local function capacity() return lp.CoreStats.Capacity.Value end
local function bagFull() return pollen() >= capacity() * cfg.bag / 100 end
local function above(part) return part.Position + Vector3.new(0, 3, 0) end

---------------------------------------------------------------- path line
local line = Instance.new("Folder")
line.Name = "AutoQuestPath"
line.Parent = workspace
S.line = line
local segments, drawn = {}, 0

-- Draws a line through a list of ground positions. Purely visual and only on this client.
local function drawPath(list)
	drawn = cfg.showPath and #list - 1 or 0
	for k = 1, math.max(drawn, #segments) do
		local seg = segments[k]
		if k <= drawn then
			if not seg then
				seg = Instance.new("Part")
				seg.Anchored, seg.CanCollide, seg.CanQuery, seg.CanTouch, seg.CastShadow = true, false, false, false, false
				seg.Material = Enum.Material.Neon
				seg.Parent = line
				segments[k] = seg
			end
			local a, b = list[k] + Vector3.new(0, 0.6, 0), list[k + 1] + Vector3.new(0, 0.6, 0)
			local len = (b - a).Magnitude
			if len > 0.05 then
				seg.Color = Color3.fromHex(cfg.lineColor)
				seg.Size = Vector3.new(cfg.lineWidth / 100, 0.15, len)
				seg.CFrame = CFrame.lookAt((a + b) / 2, b)
				seg.Transparency = 0.25
			else
				seg.Transparency = 1
			end
		elseif seg then
			seg.Transparency = 1
		end
	end
end
local function clearPath() drawPath({}) end
local function passed(index) -- hide everything before waypoint `index`
	for k = 1, math.min(index - 1, #segments) do segments[k].Transparency = 1 end
end

---------------------------------------------------------------- walking
-- Walk straight to a point. Returns false when stuck, on timeout or when plans change.
local function step(pos, tol, timeout, tick)
	local h, r = body()
	if not h then return false end
	h:MoveTo(pos)
	local t0 = os.clock()
	local last, moved = r.Position, t0
	while S.running and not S.replan and os.clock() - t0 < timeout do
		if h.Health <= 0 or not r.Parent then return false end
		if flat(r.Position, pos) <= tol then return true end
		if tick and tick() then return true end
		if (r.Position - last).Magnitude > 1 then
			last, moved = r.Position, os.clock()
		elseif os.clock() - moved > 0.8 then
			return false
		end
		task.wait()
	end
	return false
end

-- What is underfoot at a position. Lava is a solid floor in this game, so the path finder has to be told to stay off it.
local function ground(pos, depth)
	local params = RaycastParams.new()
	params.FilterType, params.RespectCanCollide = Enum.RaycastFilterType.Exclude, true
	params.FilterDescendantsInstances = { lp.Character, line, workspace.Monsters }
	return workspace:Raycast(pos + Vector3.new(0, 3, 0), Vector3.new(0, -(depth or 40), 0), params), params
end
local function isLava(pos)
	local hit = ground(pos)
	return hit ~= nil and hit.Instance.Name == "Lava"
end
local function lavaNear(pos)
	for a = 0, 315, 45 do
		if isLava(pos + Vector3.new(math.cos(math.rad(a)) * 5, 0, math.sin(math.rad(a)) * 5)) then return true end
	end
	return false
end

local function makePath(from, to)
	local p = PFS:CreatePath({
		AgentRadius = 2.5, AgentHeight = 5, AgentCanJump = true, WaypointSpacing = 6,
		Costs = not isLava(from) and { Neon = math.huge } or nil, -- lava is Neon. Already in it: any way out will do
	})
	local ok = pcall(p.ComputeAsync, p, from, to)
	return ok and p.Status == Enum.PathStatus.Success and p:GetWaypoints() or nil
end

-- Can we walk from a to b in a straight line: nothing in the way, and safe level ground all along
local function clear(a, b)
	local way, len = b - a, flat(a, b)
	if len < 0.1 or math.abs(way.Y) > len * 0.5 then return false end
	local _, params = ground(a)
	if workspace:Spherecast(a + Vector3.new(0, 3, 0), 1.9, way, params) then return false end
	local side = Vector3.new(-way.Z, 0, way.X).Unit * 1.5
	for d = 3, len, 3 do
		local at = a + way * (d / len)
		for _, off in ipairs({ side, -side }) do
			local hit = ground(at + off, 6)
			if not hit or hit.Instance.Name == "Lava" or math.abs(hit.Position.Y - at.Y) > 1.6 then return false end
		end
	end
	return true
end

-- Cut the zigzags out of a path. Jumps and climbs stay as they are.
local function straighten(points)
	local out, i = { points[1] }, 1
	local function walks(k) return points[k] and points[k].Action == Enum.PathWaypointAction.Walk end
	while i < #points do
		local j = i + 1
		while walks(j) and walks(j + 1) and j - i < 8 and clear(points[i].Position, points[j + 1].Position) do j += 1 end
		table.insert(out, points[j])
		i = j
	end
	return out
end

-- Last index of a near-vertical run of waypoints starting at i, or nil.
local function ladderEnd(points, i)
	if points[i].Action ~= Enum.PathWaypointAction.Jump then return nil end
	local j = i
	while points[j + 1] and flat(points[j + 1].Position, points[j].Position) <= 2.5
		and points[j + 1].Position.Y >= points[j].Position.Y - 0.5 do
		j += 1
	end
	return points[j].Position.Y - points[i].Position.Y >= 6 and j or nil
end

-- Climb the middle of the rungs next to points[i..j]. Returns nil if there are no rungs.
local function climb(points, i, j)
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { lp.Character }
	local seen, rungs = {}, {}
	for k = i, j do
		for _, p in workspace:GetPartBoundsInRadius(points[k].Position, 5, params) do
			if not seen[p] and p.CanCollide and p.Anchored then
				seen[p] = true
				local axes = {
					{ p.Size.X, p.CFrame.RightVector }, { p.Size.Y, p.CFrame.UpVector }, { p.Size.Z, p.CFrame.LookVector },
				}
				table.sort(axes, function(a, b) return a[1] < b[1] end)
				if axes[2][1] < 2 and axes[3][1] >= 3 and math.abs(axes[3][2].Y) < 0.4 then
					table.insert(rungs, { pos = p.Position, axis = axes[3][2] })
				end
			end
		end
	end
	if #rungs < 2 then return nil end
	table.sort(rungs, function(a, b) return a.pos.Y < b.pos.Y end)

	local exit = points[math.min(j + 1, #points)].Position
	local low, axis = rungs[1].pos, rungs[1].axis
	local dir = Vector3.new(-axis.Z, 0, axis.X).Unit
	if dir:Dot(exit - low) < 0 then dir = -dir end

	step(low - dir * 4, 1.5, 3)
	local t0, bestY, lastGain = os.clock(), -math.huge, os.clock()
	while S.running and not S.replan and os.clock() - t0 < 15 do
		local h, r = body()
		if not h then return false end
		if r.Position.Y > exit.Y + 1.5 and (r.Position - rungs[#rungs].pos):Dot(dir) > 2 then return true end
		h:MoveTo(r.Position + dir * 10)
		if r.Position.Y > bestY + 0.3 then bestY, lastGain = r.Position.Y, os.clock() end
		-- Jumping while climbing lets go, so only hop when standing still at the bottom.
		if os.clock() - lastGain > 1.5 then
			if h:GetState() ~= Enum.HumanoidStateType.Climbing then h.Jump = true end
			lastGain = os.clock()
		end
		task.wait()
	end
	return false
end

-- Pathfind to a position, recomputing when stuck. Ends early, as a success, when enough() says so.
local function walkTo(pos, tol, enough)
	local function there(r) return flat(r.Position, pos) <= tol and math.abs(r.Position.Y - pos.Y) < 12 end
	local blocked = 0
	for try = 1, 10 do
		local h, r = body()
		if not h or S.replan then return false end
		if there(r) then return true end
		local points = makePath(r.Position, pos)
		if points then
			points = straighten(points)
			local spots = {}
			for k, w in ipairs(points) do spots[k] = w.Position end
			drawPath(spots)
			local i = 2
			while i <= #points do
				if not S.running or S.replan then return false end
				passed(i - 1)
				local top = ladderEnd(points, i)
				local climbed = top and climb(points, i, top)
				if climbed then
					i = top + 1
				elseif climbed == false then
					break
				else
					if points[i].Action == Enum.PathWaypointAction.Jump then h.Jump = true end
					-- Take off right at the edge when the next jump is over lava
					local after = points[i + 1]
					local edge = after and after.Action == Enum.PathWaypointAction.Jump and lavaNear(points[i].Position)
					local _, me = body()
					local far = me and flat(me.Position, points[i].Position) or 0
					local reached = step(points[i].Position, edge and 1 or 3, 2 + far / 10, enough)
					if enough and enough() then return true end
					if not reached then
						local _, at = body()
						if at and h:GetState() ~= Enum.HumanoidStateType.Climbing and not lavaNear(at.Position) then
							h.Jump = true
							-- Still stuck after a hop: step aside before trying again
							if try % 2 == 0 then
								local a = math.random() * 2 * math.pi
								step(at.Position + Vector3.new(math.cos(a) * 6, 0, math.sin(a) * 6), 1.5, 0.6)
							end
						end
						break
					end
					i += 1
				end
			end
		elseif blocked >= 2 then
			return false
		else
			blocked += 1
			if not lavaNear(r.Position) then h.Jump = true end
			task.wait(0.5)
		end
	end
	local _, r = body()
	return r ~= nil and there(r)
end

-- Same, but something that can't be reached is left alone for a while
local function goTo(pos, tol, name, seconds, why)
	if walkTo(pos, tol) then return true end
	if S.running and not S.replan then skip(name, why or "could not reach it", seconds or 1800) end
	return false
end

---------------------------------------------------------------- quests and planning
local function taskText(t)
	if type(t.Description) == "string" then return t.Description end
	return tostring(t.Type) .. (t.Tag and " (" .. tostring(t.Tag) .. ")" or "")
end

local function readQuests()
	local stats, out = Stats:Get(), {}
	for _, a in ipairs(stats.Quests.Active) do
		local def = Quests:Get(a.Name)
		local ok, prog = pcall(function() return Quests:GetProgression(def.Tasks, stats, a.StartValues) end)
		-- Hidden quests are retired ones left over in the save. The game does not list them or let them be turned in.
		if def and ok and not def.Hidden then
			local finished, sum, nextTask = 0, 0, nil
			for i, t in ipairs(def.Tasks) do
				local f = prog[i] and prog[i][1] or 0
				sum += math.clamp(f, 0, 1)
				if f >= 1 then finished += 1 elseif not nextTask then nextTask = taskText(t) end
			end
			table.insert(out, {
				name = a.Name, title = type(def.DisplayName) == "string" and def.DisplayName or a.Name,
				npc = def.NPC, tasks = def.Tasks, progress = prog, finished = finished,
				total = #def.Tasks, pct = sum / math.max(1, #def.Tasks), nextTask = nextTask,
				done = finished == #def.Tasks,
			})
		end
	end
	return out
end

-- Every unfinished task of quests that are not switched off: for quest, task, have, need, index in todo(quests)
local function todo(quests)
	return coroutine.wrap(function()
		for _, q in ipairs(quests) do
			for i, t in ipairs(cfg.off[q.name] and {} or q.tasks) do
				local p = q.progress[i]
				if p and p[1] < 1 then coroutine.yield(q, t, tonumber(p[2]) or 0, tonumber(p[3]) or 1, i) end
			end
		end
	end)
end

local function zoneNumber(zone, name)
	local v = zone:FindFirstChild(name)
	return v and tonumber(v.Value) or 0
end

local function fields()
	local out = {}
	for _, z in workspace.FlowerZones:GetChildren() do
		if not z:FindFirstChild("PlaceType") and not z:FindFirstChild("Challenge") then table.insert(out, z) end
	end
	table.sort(out, function(a, b) return a.Name < b.Name end)
	return out
end

-- Looking ahead: which items quests want, which quests pay them out, and what later quests will ask for
local X = { soon = {}, soonAt = -1e9, short = {}, areas = {} }
S.X = X
X.NPCs = require(RS.NPCs)
X.prizes = require(RS.Utils.BrownBearPrizes)
X.petals = require(RS.PetalTypes)
X.POOL = "Brown Bear 2" -- Brown Bear's repeat quests, with a prize every fifth one
X.SAVE = { ["Have Items"] = true, ["Use Items"] = true, ["Donate To Wind Shrine"] = true, ["Obtain To Give"] = true }

-- Items that unfinished "Collect ..." tasks still want: name -> { have, need }
function X.wanted(quests)
	local out = {}
	for _, t, have, need in todo(quests) do
		if t.Type == "Collect Items" and t.Item and not t.Source then out[t.Item] = { have = have, need = need } end
	end
	return out
end

-- Brown Bear's next prize that has this item: how many quests away, and how many you get
function X.bearPrize(item)
	local done = Stats:Get().Totals.QuestPoolCounts[X.POOL] or 0
	for n = done + 1, done + 15 do
		local prize = X.prizes[n]
		if prize and prize.Type == item then return n - done, prize.Amount or 1 end
	end
end

function X.rewardAmount(def, item)
	for _, r in ipairs(type(def.Rewards) == "table" and def.Rewards or {}) do
		if r.Type == item then return tonumber(r.Amount) or 1 end
	end
end

-- Quests that pay out something another quest is waiting for go first
function X.weight(q, wanted)
	if not cfg.chase then return 1 end
	local def = Quests:Get(q.name)
	for item in pairs(wanted) do
		if X.rewardAmount(def, item) or def.Pool == X.POOL and X.bearPrize(item) then return 5 end
	end
	return 1
end

-- The next quests of every bear, and what they need. Refreshed every 20 seconds.
function X.upcoming()
	if os.clock() - X.soonAt < 20 then return X.soon end
	local stats, now, active, out, index = Stats:Get(), workspace:GetServerTimeNow(), {}, {}, {}
	for _, a in ipairs(stats.Quests.Active) do active[a.Name] = true end
	local function note(kind, item, amount, title, npc)
		local key = kind .. "/" .. item
		if not index[key] then
			index[key] = { kind = kind, item = item, amount = 0, title = title, npc = npc }
			table.insert(out, index[key])
		end
		index[key].amount += amount
	end
	local function read(event, npc, timed)
		local name = event.Quest
		if type(name) ~= "string" or active[name] or Quests:FlaggedComplete(name, stats) then return false end
		local def = Quests:Get(name)
		local ends = def and def.Expiration
		if not def or def.Hidden or type(ends) == "number" and ends <= now or timed and type(ends) ~= "number" then return false end
		local title = type(def.DisplayName) == "string" and def.DisplayName or name
		for _, t in ipairs(def.Tasks) do
			local pack = t.Type == "Obtain To Give" and t.Pack
			local item = pack and pack.Type or t.Type == "Feed Treats" and "Treat" or t.Type == "Use Gumdrops" and "Gumdrops" or t.Item
			local amount = tonumber(pack and pack.Amount or t.Amount) or 1
			if pack and pack.Category == "Sticker" then
				local names = type(item) == "table" and item or { tostring(item) }
				note("sticker", table.concat(names, ", ", 1, math.min(2, #names)) .. (#names > 2 and " +" .. #names - 2 or ""), 1, title, npc)
			elseif type(item) == "string" and t.Type == "Collect Items" then
				note("later", item, amount, title, npc)
			elseif type(item) == "string" and (X.SAVE[t.Type] or t.Type == "Feed Treats" or t.Type == "Use Gumdrops") then
				note("save", item, amount, title, npc)
			end
		end
		return true
	end
	for _, model in ipairs(workspace.NPCs:GetChildren()) do
		local npc = X.NPCs.Get(model.Name)
		if npc then
			for _, event in ipairs(npc.OverrideEvents) do read(event, model.Name, true) end
			local found = 0
			for i = tonumber((X.NPCs.GetEventPhase(model.Name, stats))) or 1, #npc.Events do
				if read(npc.Events[i], model.Name) then found += 1 end
				if found >= 3 then break end
			end
		end
	end
	X.soon, X.soonAt = out, os.clock()
	return out
end

-- How many of an item to hold on to for quests that are not here yet
function X.reserve(name)
	if not cfg.lookAhead then return 0 end
	for _, e in ipairs(X.upcoming()) do if e.kind == "save" and e.item == name then return e.amount end end
	return 0
end

-- Sum over unfinished tasks of the share of the remainder that one bag would finish.
local function scoreField(zone, quests)
	local wanted, weight = X.wanted(S.quests), {}
	local total, helps, on = 0, 0, {}
	local colours = zoneNumber(zone, "Red") + zoneNumber(zone, "Blue") + zoneNumber(zone, "White")
	local treat = zone:FindFirstChild("PrimaryTreat")
	for q, t, have, need, i in todo(quests) do
		local gain = 0
		if t.Type == "Collect Pollen" and (not t.Zone or t.Zone == zone.Name) then
			gain = capacity() * (t.Color and zoneNumber(zone, t.Color) / math.max(colours, 0.01) or 1)
		elseif t.Type == "Collect Tokens" and t.Tag == "In " .. zone.Name then
			gain = TOKENS_PER_TRIP
		elseif t.Type == "Collect Items" and treat and treat.Value == t.Item then
			gain = 1
		end
		if gain > 0 then
			if not weight[q] then
				weight[q] = X.weight(q, wanted)
				table.insert(on, { name = q.name, step = i })
			end
			total += math.min(1, gain / math.max(1, need - have)) * weight[q]
			helps += 1
		end
	end
	-- A small nudge towards fields that drop something a later quest will need
	if treat and cfg.lookAhead and cfg.mode == "most" and (Stats:Get().Eggs[treat.Value] or 0) < X.reserve(treat.Value) then total += 0.1 end
	if treat and X.short[treat.Value] and cfg.mode == "most" then total += 0.1 end -- same for the next upgrade
	return total, helps, on
end

local function bestField(quests, from)
	local list = {}
	for _, zone in fields() do
		if not skipped(zone.Name) and not X.guarded(zone) then
			local score, helps = scoreField(zone, quests)
			if score > 0 then table.insert(list, { zone = zone, score = score, helps = helps }) end
		end
	end
	table.sort(list, function(a, b) return a.score > b.score end)
	for _, e in ipairs(list) do
		if makePath(from, e.zone.Position + Vector3.new(0, 4, 0)) then return e.zone, e.helps end
		skip(e.zone.Name, "no walkable path", 1800)
	end
end

local function pickField(quests, from)
	local chosen = workspace.FlowerZones:FindFirstChild(cfg.field)
	if cfg.field ~= "" and not (chosen and X.guarded(chosen)) then
		local zone = chosen
		if zone and not skipped(cfg.field) and makePath(from, zone.Position + Vector3.new(0, 4, 0)) then
			local _, helps = scoreField(zone, quests)
			return zone, helps
		end
		say("can't walk to " .. cfg.field .. ", back to automatic")
		cfg.field = ""
		save()
	end
	local wanted = {}
	for _, q in ipairs(quests) do
		if not q.done and not cfg.off[q.name] then table.insert(wanted, q) end
	end
	if cfg.mode == "one" then
		local items = X.wanted(quests)
		table.sort(wanted, function(a, b)
			local x, y = X.weight(a, items), X.weight(b, items)
			if x ~= y then return x > y end
			return a.pct > b.pct
		end)
		for _, q in ipairs(wanted) do
			local zone, helps = bestField({ q }, from)
			if zone then return zone, helps, q.title end
		end
		return nil
	end
	return bestField(wanted, from)
end

---------------------------------------------------------------- collecting
local function inZone(zone, pos, margin)
	local p = zone.CFrame:PointToObjectSpace(pos)
	return math.abs(p.X) < zone.Size.X / 2 - margin and math.abs(p.Z) < zone.Size.Z / 2 - margin and math.abs(p.Y) < 12
end

local function nearestToken(from, range, ignore, allowed)
	local best, dist
	for _, c in workspace.Collectibles:GetChildren() do
		if c:IsA("BasePart") and c.Transparency < 0.7 and not ignore[c] and math.abs(c.Position.Y - from.Y) < 12 then
			local d = flat(c.Position, from)
			if d < range and (not dist or d < dist) and (not allowed or allowed(c.Position)) then best, dist = c, d end
		end
	end
	return best
end

-- Pick up everything lying close by
local function loot(range, seconds)
	local ignore, t0 = {}, os.clock()
	while S.running and not S.replan and os.clock() - t0 < seconds do
		local _, r = body()
		local token = r and nearestToken(r.Position, range, ignore)
		if not token then break end
		ignore[token] = true
		step(token.Position, 2, 2.5)
	end
end

---------------------------------------------------------------- items
-- Things that can be used while standing in a field. Planters, balloons and slot items need choices, so they are not here.
local FIELD_ITEMS = {
	"Gumdrops", "Snowflake", "Coconut", "Stinger", "MagicBean", "FieldDice", "SmoothDice", "LoadedDice", "JellyBeans",
	"CloudVial", "Enzymes", "Oil", "Glue", "RedExtract", "BlueExtract", "TropicalDrink", "PurplePotion", "SuperSmoothie",
	"Glitter", "Honeysuckle", "BloomShaker", "Box-O-Frogs",
}
local BAG_ITEMS = { "Micro-Converter", "Whirligig" } -- used when the bag is full instead
local lastUse = {}

local function itemCount(name) return Stats:Get().Eggs[name] or 0 end

-- How many can be spent, after "Always keep" and quests that want you to hold on to some
local function spare(name, forQuest)
	local keep = math.max(cfg.itemKeep, forQuest and 0 or X.reserve(name))
	for _, q in ipairs(S.quests) do
		for _, t in ipairs(q.tasks) do
			if t.Type == "Have Items" and t.Item == name then keep = math.max(keep, tonumber(t.Amount) or 0) end
		end
	end
	return math.max(0, itemCount(name) - keep)
end

local function useItem(name, forQuest)
	local active = Actives.Get(name)
	if not active or spare(name, forQuest) < 1 or not active:CanActivate() then return false end
	active:ClientActivate()
	lastUse[name] = os.clock()
	S.used += 1
	print("[AutoQuest] used " .. name)
	return true
end

local function useFieldItems()
	for _, name in ipairs(FIELD_ITEMS) do
		if cfg.items[name] and os.clock() - (lastUse[name] or -1e9) >= cfg.itemEvery and useItem(name) then return end
	end
end

-- Empties the bag or gets home faster. Returns true when the walk home is no longer needed.
local function useBagItems(home)
	if bagFull() and cfg.items["Micro-Converter"] and useItem("Micro-Converter") then
		say("used a Micro-Converter")
		task.wait(3)
		if not bagFull() then return true end
	end
	local _, r = body()
	if cfg.items.Whirligig and r and flat(r.Position, home.Platform.Position) > 80 and useItem("Whirligig") then
		say("used a Whirligig to get home")
		task.wait(3)
	end
	return false
end

-- Closest thing in a list of { key, pos } that can be walked to. Ones that can't are left alone for a while.
local function closest(list, from, place, why, seconds)
	for _, e in ipairs(list) do e.dist = (e.pos - from).Magnitude end
	table.sort(list, function(a, b) return a.dist < b.dist end)
	for _, e in ipairs(list) do
		e.spot = place(e)
		if e.spot and makePath(from, e.spot) then return e end
		skip(e.key, why or "no walkable path", seconds or 1800)
	end
end

---------------------------------------------------------------- mobs
local MOBS = {
	{ "Ladybug", "Ladybugs", "Mushroom, Clover, Strawberry" },
	{ "Rhino Beetle", "Rhino beetles", "Blue Flower, Clover, Bamboo" },
	{ "Spider", "Spider", "Spider Field" },
	{ "Mantis", "Mantises", "Pineapple, Pine Tree" },
	{ "Scorpion", "Scorpions", "Rose Field" },
	{ "Werewolf", "Werewolf", "Needs strong bees" },
}

-- Living mobs that are after this player
local function chasers()
	local out = {}
	for _, m in workspace.Monsters:GetChildren() do
		local target, h, root = m:FindFirstChild("Target"), m:FindFirstChildOfClass("Humanoid"), m:FindFirstChild("HumanoidRootPart")
		if target and h and root and h.Health > 0 and (target.Value == lp or target.Value == lp.Character) then
			local level = m:FindFirstChild("Level")
			table.insert(out, { root = root, level = level and level.Value or 1, kind = m:FindFirstChild("MonsterType") and m.MonsterType.Value or "" })
		end
	end
	return out
end

local function killTotal()
	local kills, sum = (Stats:Get().Totals or {}).Kills or {}, 0
	for _, m in ipairs(MOBS) do sum += kills[m[1]] or 0 end
	return sum
end
local killsBefore = killTotal()

local function closestIn(area, pos, margin)
	local p, half = area.CFrame:PointToObjectSpace(pos), area.Size / 2
	local x, z = math.max(half.X - margin, 1), math.max(half.Z - margin, 1)
	return area.CFrame:PointToWorldSpace(Vector3.new(math.clamp(p.X, -x, x), math.min(half.Y, 3), math.clamp(p.Z, -z, z)))
end

local function arenaOf(spawner)
	local t = spawner:FindFirstChild("Territory")
	if t and t.Value and t.Value:IsA("BasePart") and t.Value:IsDescendantOf(workspace.FlowerZones) then return t.Value end
	local best, dist
	for _, z in fields() do
		local d = (closestIn(z, spawner.Position, 0) - spawner.Position).Magnitude
		if not dist or d < dist then best, dist = z, d end
	end
	return best
end

local function mobStat(def, name, level)
	local base, bonus = def.Stats[name] or 0, def.Stats.LevelBonuses and def.Stats.LevelBonuses[name]
	if level <= 1 or not bonus then return base end
	return type(bonus) == "number" and base + bonus * (level - 1) or bonus(level)
end

-- Compares us to a group of mobs that attack together. Ours is the damage the bees do in the time
-- the group would need to knock us out, theirs is their health. Go when ours is equal or higher.
local HITS_PER_SECOND = 0.7 -- measured: 13 total attack did about 9 damage a second
local LEVEL_PENALTY = 0.75 -- guess: bees below the mob's level miss more, per level
local function matchUp(group)
	local stats, health, danger, top = Stats:Get(), 0, 0, 1
	for _, m in ipairs(group) do
		local def = MonsterTypes.Get(m.kind)
		if not def or not def.Stats then return 0, 1e9 end
		health += mobStat(def, "Health", m.level)
		danger += mobStat(def, "AttackPower", m.level) / math.max(0.5, mobStat(def, "AttackDelay", m.level))
		top = math.max(top, m.level)
	end
	local attack = 0
	for _, column in pairs(stats.Honeycomb or {}) do
		for _, bee in pairs(column) do
			if type(bee) == "table" and bee.Type then
				attack += BeeStats.GetAttack(bee, stats) * LEVEL_PENALTY ^ math.max(0, top - (bee.Lvl or 1))
			end
		end
	end
	local h = lp.Character and lp.Character:FindFirstChildOfClass("Humanoid")
	return math.floor(attack * HITS_PER_SECOND * (h and h.MaxHealth or 100) / math.max(0.1, danger)), math.ceil(health)
end
local function strongEnough(group)
	local ours, theirs = matchUp(group)
	return ours >= theirs
end

local function mobInfo(sp)
	local kind, level = sp:FindFirstChild("MonsterType"), sp:FindFirstChild("MonsterLevel")
	return { sp = sp, key = "mob " .. sp.Name, pos = sp.Position, kind = kind and kind.Value or "", level = level and level:IsA("ValueBase") and level.Value or 1 }
end

-- Seconds until a mob is back, 0 when it is up
local function respawnIn(sp)
	local last = (Stats:Get().MonsterTimes or {})[sp.Name]
	return last and math.max(0, (MonsterTools.GetSpawnerCooldown(sp.Name) or 300) + 2 - (OsTime() - last)) or 0
end

-- Everything that would come at us along with this mob
local function groupOf(sp)
	local group = { mobInfo(sp) }
	local home = sp:FindFirstChild("Territory")
	for _, other in workspace.MonsterSpawners:GetChildren() do
		local t = other:FindFirstChild("Territory")
		if other ~= sp and home and t and t.Value == home.Value and respawnIn(other) == 0 then
			table.insert(group, mobInfo(other))
		end
	end
	return group
end
S.matchUp, S.groupOf = matchUp, groupOf

-- Name of a mob that is up in this field and would beat us, or nil when it is safe
function X.guarded(zone)
	local group = {}
	for _, sp in workspace.MonsterSpawners:GetChildren() do
		local mob = mobInfo(sp)
		if X.areas[sp] == nil then
			local t, common = sp:FindFirstChild("Territory"), false
			for _, m in ipairs(MOBS) do common = common or m[1] == mob.kind end
			-- Cave bosses have their own room, so those only count when their territory is a field
			X.areas[sp] = (common or t and t.Value and t.Value:IsDescendantOf(workspace.FlowerZones)) and arenaOf(sp) or false
		end
		if X.areas[sp] == zone and respawnIn(sp) <= 3 then table.insert(group, mob) end
	end
	return #group > 0 and not strongEnough(group) and group[1].kind or nil
end

function X.zoneAt(pos)
	for _, zone in fields() do if inZone(zone, pos, 0) then return zone end end
end

-- Why we should leave right now, or nil. Mobs we would beat are no reason to stop.
function X.threat(zone)
	local h, r = body()
	if not h then return "not alive" end
	if h.Health < h.MaxHealth * cfg.retreat / 100 then return "low health" end
	local foes = {}
	for _, f in ipairs(chasers()) do if flat(f.root.Position, r.Position) < 60 then table.insert(foes, f) end end
	if #foes > 0 and not strongEnough(foes) then return "a stronger " .. foes[1].kind .. " is after me" end
	local mob = zone and X.guarded(zone)
	return mob and "the " .. mob .. " there is stronger than me" or nil
end
local function readySpawner()
	local h, r = body()
	if not r or h.Health < h.MaxHealth * 0.8 then return end -- heal up first
	local list = {}
	for _, sp in workspace.MonsterSpawners:GetChildren() do
		local mob = mobInfo(sp)
		if cfg.mobs[mob.kind] and not skipped(mob.key) and respawnIn(sp) == 0 and strongEnough(groupOf(sp)) then table.insert(list, mob) end
	end
	return closest(list, r.Position, function(e)
		e.arena = arenaOf(e.sp)
		return e.arena and closestIn(e.arena, e.pos, 16) + Vector3.new(0, 2, 0)
	end)
end

-- Circle whatever is chasing us, just outside its reach, while the bees attack it.
-- Returns "clear", "none" (nothing came), "hurt" or "slow".
local function fight(arena, patience)
	local t0, lastSeen, spin, lastFlip, lastJump = os.clock(), nil, 1, 0, 0
	while S.running and not S.replan do
		local c = lp.Character
		local h, r = c and c:FindFirstChildOfClass("Humanoid"), c and c:FindFirstChild("HumanoidRootPart")
		if not h or not r or h.Health <= h.MaxHealth * cfg.retreat / 100 then return "hurt" end
		if os.clock() - t0 > 100 then return "slow" end
		Collect.Run()

		-- Push away from every mob nearby, the close ones most
		local foe, dist, push = nil, nil, Vector3.zero
		for _, f in ipairs(chasers()) do
			local away = Vector3.new(r.Position.X - f.root.Position.X, 0, r.Position.Z - f.root.Position.Z)
			local d = math.max(away.Magnitude, 1)
			if d < 90 then
				push += away / d ^ 3
				if not dist or d < dist then foe, dist = f, d end
			end
		end
		if not foe then
			if lastSeen and os.clock() - lastSeen > 1.5 then return "clear" end
			if not lastSeen and os.clock() - t0 > patience then return "none" end
		else
			lastSeen = os.clock()
			local def = MonsterTypes.Get(foe.kind)
			local reach = def and def.Stats and def.Stats.AttackRadius or 12
			-- They leap at where we stand, so never stop: mostly away when close, sideways when far
			local dir = push.Magnitude > 1e-6 and push.Unit or Vector3.xAxis
			local angle = dist < reach + 4 and 40 or dist < reach + 14 and 70 or 95
			local want = r.Position + CFrame.Angles(0, math.rad(angle) * spin, 0):VectorToWorldSpace(dir) * 14
			local goal = closestIn(arena, want, 6)
			-- Cornered: slide along the edge the other way instead of pushing into it
			if flat(goal, r.Position) < 7 then
				local side = Vector3.new(-dir.Z, 0, dir.X) * 16
				local a, b = closestIn(arena, r.Position + side, 6), closestIn(arena, r.Position - side, 6)
				goal = flat(a, foe.root.Position) > flat(b, foe.root.Position) and a or b
				if os.clock() - lastFlip > 1.5 then spin, lastFlip = -spin, os.clock() end
			end
			h:MoveTo(Vector3.new(goal.X, r.Position.Y, goal.Z))
			if dist < reach + 2 and os.clock() - lastJump > 0.8 then h.Jump, lastJump = true, os.clock() end
		end
		task.wait(0.05)
	end
	return "stopped"
end

local function recover(home)
	say("low health, resting at the hive")
	walkTo(above(home.Platform), 6)
	local t0 = os.clock()
	while S.running and not S.replan and os.clock() - t0 < 60 do
		local h = body()
		if h and h.Health >= h.MaxHealth * 0.9 then return end
		task.wait(0.5)
	end
end

local function hunt(home, mob)
	say("hunting " .. mob.kind .. " in " .. mob.arena.Name)
	local before = (Stats:Get().MonsterTimes or {})[mob.sp.Name] or 0
	local function noticed()
		local _, r = body()
		if not r or not inZone(mob.arena, r.Position, 0) then return false end
		for _, f in ipairs(chasers()) do
			if flat(f.root.Position, r.Position) < 60 then return true end
		end
		return false
	end
	if not walkTo(mob.spot, 8, noticed) then
		if S.running and not S.replan then skip(mob.key, "could not reach it", 900) end
		return
	end
	say("fighting " .. mob.kind)
	local result = fight(mob.arena, 10)
	task.wait(0.5)
	if ((Stats:Get().MonsterTimes or {})[mob.sp.Name] or 0) > before then
		say("beat a " .. mob.kind)
		loot(45, 12)
	elseif result == "hurt" or result == "slow" then
		skip(mob.key, "won last time", 600)
	elseif result == "none" or result == "clear" then
		skip(mob.key, "did not show up", 300)
	end
	if result == "hurt" then recover(home) end
end

---------------------------------------------------------------- blooms and stickers
local function spotKey(kind, pos) return ("%s %d %d"):format(kind, pos.X // 4, pos.Z // 4) end

-- Colours of petals that unfinished tasks want ("Any" for all), or nil when no quest needs blooms
-- Second result: the quests that want them
function X.petalNeed()
	local need, on = nil, {}
	for q, t, _, _, i in todo(S.quests) do
		local tag = type(t.Tag) == "table" and t.Tag or {}
		if tag[1] == "Petals" and tag[2] == "Caught" or tag[1] == "Blooms" then
			need = need or {}
			need[tag[1] == "Petals" and X.petals[tag[3]] and tag[3] or "Any"] = true
			table.insert(on, { name = q.name, step = i })
		end
	end
	return need, on
end

-- A bloom's countdown in seconds, and how much it still takes to pop it
function X.bloomState(plant)
	local timer, score = plant:FindFirstChild("TimeLabel", true), plant:FindFirstChild("StatsLabel", true)
	local have, need = (score and score.Text or ""):gsub(",", ""):match("(%d+) / (%d+)")
	return tonumber(timer and timer.Text) or 0, (tonumber(need) or math.huge) - (tonumber(have) or 0)
end
X.popRate = 15 -- progress a second, corrected after every bloom

function X.nextBloom()
	local need = cfg.chase and X.petalNeed()
	local plants = workspace:FindFirstChild("Happenings") and workspace.Happenings:FindFirstChild("PoppablePlants")
	local _, r = body()
	if not need or not plants or not r then return end
	local list = {}
	for _, plant in ipairs(plants:GetChildren()) do
		local core = plant:FindFirstChild("CorePart") or plant.PrimaryPart
		local helps = need.Any
		for _, petal in ipairs(helps and {} or plant:GetChildren()) do
			for colour in pairs(need) do
				if petal.Name == "Petal" and petal.Color == X.petals[colour].Color then helps = true end
			end
		end
		local key = core and helps and core.Size.X > 0.3 and spotKey("bloom", core.Position)
		local zone = key and X.zoneAt(core.Position)
		-- Only ones we can get to and finish before they are gone
		local left, need = X.bloomState(plant)
		local h = body()
		local walk = key and (core.Position - r.Position).Magnitude * 1.3 / math.max(16, h and h.WalkSpeed or 16) or 0
		if key and walk + need / X.popRate < left and not skipped(key) and not (zone and X.guarded(zone)) then table.insert(list, { key = key, pos = core.Position, plant = plant }) end
	end
	return closest(list, r.Position, function(e) return e.pos + Vector3.new(0, 2, 0) end, nil, 300)
end

-- Still there? Blooms that run out of time shrink away before the game removes them.
function X.blooming(bloom)
	local core = bloom.plant.Parent and bloom.plant.Parent.Name == "PoppablePlants" and bloom.plant:FindFirstChild("CorePart")
	if not core then return false end
	bloom.size = math.max(bloom.size or 0, core.Size.X)
	return core.Size.X > bloom.size * 0.5
end

-- Swing at the bloom and stand under the petals as they float down
function X.popBloom(bloom)
	say("going to a bloom for its petals")
	local function vanished() return not X.blooming(bloom) end
	if not walkTo(bloom.spot, 7, vanished) then
		if S.running and not S.replan then skip(bloom.key, "could not reach it", 300) end
		return
	end
	if vanished() then say("that bloom is gone") return end
	say("popping a bloom")
	local zone, label = X.zoneAt(bloom.pos), bloom.plant:FindFirstChild("StatsLabel", true)
	local t0, turn, gone, petal, why = os.clock(), 0, nil, nil, nil
	local text, gained, looked = "", t0, 0
	local _, first = X.bloomState(bloom.plant)
	local least = first
	local function swing() Collect.Run() return bagFull() end
	while S.running and not S.replan and not bagFull() and os.clock() - t0 < 150 do
		local _, r = body()
		if not r then return end
		if os.clock() - looked > 0.3 then
			looked = os.clock()
			why = X.threat(zone)
			if why then break end
		end
		-- Stay with one petal until it is caught or on the ground, then take the closest of the rest
		local function falling(p) return p.Parent == workspace.Particles and p.Position.Y > r.Position.Y - 3 end
		if petal and not falling(petal) then petal = nil end
		local dist
		for _, p in ipairs(petal and {} or workspace.Particles:GetChildren()) do
			if p.Name == "PetalPart" and p:IsA("BasePart") and falling(p) then
				local d = flat(p.Position, r.Position)
				if d < 60 and (not dist or d < dist) then petal, dist = p, d end
			end
		end
		if vanished() then
			gone = gone or os.clock()
			if os.clock() - gone > (petal and 7 or 0.8) then break end
		elseif label and label.Text ~= text then
			text, gained = label.Text, os.clock()
			_, least = X.bloomState(bloom.plant)
			if os.clock() - t0 > 2 then X.lastRate = (first - least) / (os.clock() - t0) end
		elseif os.clock() - gained > 8 then
			why = "getting nowhere"
			break
		end
		if petal then
			step(Vector3.new(petal.Position.X, r.Position.Y, petal.Position.Z), 1, 0.15, swing)
		elseif not gone then
			turn += 0.8
			step(Vector3.new(bloom.pos.X + math.cos(turn) * 5, r.Position.Y, bloom.pos.Z + math.sin(turn) * 5), 1.5, 1, swing)
		end
		swing()
		task.wait() -- step() returns at once when already there, and a loop that never waits freezes the game
	end
	if X.lastRate then X.popRate, X.lastRate = math.clamp((X.popRate + X.lastRate) / 2, 5, 1000), nil end
	if why then skip(bloom.key, why, 300) return end
	loot(30, 6)
end

-- A walkable place near enough to click a sticker
function X.standNear(pos, from)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { lp.Character, workspace.HiddenStickers, line }
	local tries = 0
	for _, away in ipairs({ 6, 14, 24, 34, 40 }) do
		for angle = 0, 330, 30 do
			local a = math.rad(angle)
			for _, up in ipairs({ 8, 40 }) do
				local hit = workspace:Raycast(pos + Vector3.new(math.cos(a) * away, up, math.sin(a) * away), Vector3.new(0, -90, 0), params)
				local spot = hit and hit.Position + Vector3.new(0, 3, 0)
				if spot and hit.Normal.Y > 0.7 and hit.Instance.CanCollide and hit.Instance.Name ~= "Lava" and (spot - pos).Magnitude < 42 then
					tries += 1
					if tries > 40 then return end
					if makePath(from, spot) then return spot end
				end
			end
		end
	end
end

function X.nextSticker()
	local folder = cfg.stickers and workspace:FindFirstChild("HiddenStickers")
	local _, r = body()
	if not folder or not r then return end
	local list = {}
	for _, part in ipairs(folder:GetChildren()) do
		local click, decal = part:FindFirstChild("ClickDetector"), part:FindFirstChild("Decal")
		local key = spotKey("sticker", part.Position)
		-- Ones only the Sticker-Seeker tool shows are invisible and can't be clicked, so leave those
		if click and click.MaxActivationDistance > 0 and decal and decal.Transparency < 1 and not skipped(key) then
			table.insert(list, { key = key, pos = part.Position, part = part, click = click })
		end
	end
	return closest(list, r.Position, function(e) return X.standNear(e.pos, r.Position) end, "can't get close enough")
end

function X.takeSticker(e)
	say("going to a hidden sticker")
	local arrived = walkTo(e.spot, 5)
	local _, r = body()
	if not r or S.replan or not S.running then return end
	if not e.part.Parent then say("someone else got that sticker first") return end
	if not arrived or (r.Position - e.pos).Magnitude > e.click.MaxActivationDistance then skip(e.key, "could not get close enough", 1800) return end
	fireclickdetector(e.click)
	local t0 = os.clock()
	while e.part.Parent and os.clock() - t0 < 4 do task.wait(0.1) end
	if e.part.Parent then skip(e.key, "the game did not hand it over", 1800) return end
	S.stickers += 1
	say("picked up a hidden sticker")
end

-- Something worth leaving a field for? Looks for paths in the background, so we never stand still for it.
function X.interrupt()
	if X.found then X.found = nil return true end
	if not X.looking and os.clock() - (X.checked or 0) > 10 then
		X.looking = true
		task.spawn(function()
			local ok, found = pcall(function() return X.nextSticker() or X.nextBloom() end)
			X.found, X.looking, X.checked = ok and found ~= nil or nil, false, os.clock()
		end)
	end
	return false
end

---------------------------------------------------------------- farming
local function farm(zone, home)
	local ignore, t0 = {}, os.clock()
	local function allowed(pos) return inZone(zone, pos, 2) end
	local looked, why = 0, nil
	local function danger()
		if os.clock() - looked > 0.3 then looked, why = os.clock(), X.threat(zone) end
		return why ~= nil
	end
	local function tick()
		Collect.Run()
		return bagFull() or danger()
	end
	while S.running and not S.replan and not bagFull() and os.clock() - t0 < 300 do
		local _, r = body()
		if not r then return end
		if danger() then
			if why == "low health" then recover(home) else skip(zone.Name, why, 120) end
			return
		end
		if not inZone(zone, r.Position, 0) and not walkTo(zone.Position + Vector3.new(0, 4, 0), 12) then return end
		if X.interrupt() then return end
		useFieldItems()
		local after = chasers()
		for _, foe in ipairs(after) do
			if cfg.mobs[foe.kind] and strongEnough(after) then
				local result = fight(zone, 1)
				if result == "hurt" or result == "slow" then
					-- Farm somewhere else for a bit so it does not get us again
					if cfg.field ~= zone.Name then skip(zone.Name, "a mob there is too strong", 300) end
					recover(home)
					return
				end
				if result == "clear" then loot(30, 8) end
				break
			end
		end
		_, r = body()
		if not r then return end
		local token = cfg.tokens and nearestToken(r.Position, 45, ignore, allowed)
		local ground = Vector3.new(r.Position.X, zone.Position.Y + zone.Size.Y / 2 + 0.3, r.Position.Z) -- just above the flowers
		if token then
			ignore[token] = true
			drawPath({ ground, Vector3.new(token.Position.X, ground.Y, token.Position.Z) })
			step(token.Position, 2, 4, tick)
		else
			local x = (math.random() - 0.5) * (zone.Size.X - 24)
			local z = (math.random() - 0.5) * (zone.Size.Z - 24)
			local spot = zone.CFrame:PointToWorldSpace(Vector3.new(x, 0, z))
			drawPath({ ground, Vector3.new(spot.X, ground.Y, spot.Z) })
			step(spot, 3, 4, tick)
		end
	end
end

---------------------------------------------------------------- hive
local function platform(owner)
	for _, p in workspace.HivePlatforms:GetChildren() do
		local ref = p:FindFirstChild("PlayerRef")
		if ref and ref.Value == owner and p:FindFirstChild("Platform") then return p end
	end
end

local function claimHive()
	local plat = platform(nil)
	if not plat then say("no free hive in this server") return false end
	say("claiming a hive")
	if walkTo(above(plat.Platform), 6) and HiveAct.Search(lp) == plat then
		HiveAct.ButtonEffect(lp, plat)
		task.wait(2)
	end
	return platform(lp) ~= nil
end

local function convert(plat)
	say(("bag %d/%d, going to hive"):format(pollen(), capacity()))
	if not walkTo(above(plat.Platform), 6) then return end
	say("making honey")
	local t0, lastPress = os.clock(), 0
	while S.running and pollen() > 0 and os.clock() - t0 < 300 do
		local comb = lp:FindFirstChild("Honeycomb")
		local phase = comb and comb.Value and comb.Value:FindFirstChild("Phase")
		-- Only press while idle: pressing again would stop the conversion.
		if phase and phase.Value == "Idle" and os.clock() - lastPress > 4 and HiveAct.Search(lp) == plat then
			lastPress = os.clock()
			HiveAct.ButtonEffect(lp, plat)
		end
		task.wait(0.5)
	end
	if pollen() <= 0 then S.trips += 1 end
end

---------------------------------------------------------------- NPCs
local function presentWanted()
	for _, t in todo(readQuests()) do
		if t.Type == "Give Presents" or t.Type == "Deliver Presents" then return true end
	end
	return false
end

-- Which choice to click: hand over a present if a quest needs it, otherwise just talk.
-- Nothing for questions we don't know, since some choices spend things.
local function chooseOption(frame)
	local talkTo, present
	for i = 1, 3 do
		local b = frame:FindFirstChild("Option" .. i)
		if b and b.Visible and b.TextTransparency < 0.5 then
			if b.Text:find("Talk to ", 1, true) then talkTo = talkTo or b end
			if b.Text:find("Give Present", 1, true) then present = present or b end
		end
	end
	return present and presentWanted() and present or talkTo
end
S.chooseOption = chooseOption

-- Opens the dialogue and clicks through it. Returns false after leaving a question it doesn't know.
local function talk(npc)
	local active = lp.PlayerGui.Camera.Controllers.NPC.ActiveNPC
	local gui = lp.PlayerGui.ScreenGui.NPC
	if NpcAct.Search(lp) ~= npc then return true end
	if active.Value ~= npc then NpcAct.ButtonEffect(lp, npc) end
	task.wait(1.5)
	local t0, picks, known = os.clock(), 0, true
	while S.running and active.Value == npc and os.clock() - t0 < 60 do
		if gui.OptionFrame.Visible then
			local pick = picks < 3 and chooseOption(gui.OptionFrame)
			if pick then
				picks += 1
				say("picking: " .. pick.Text:gsub("^%W+", ""))
				task.wait(0.4) -- the game ignores clicks right after the choices appear
				firesignal(pick.MouseButton1Click)
				task.wait(0.6)
			else
				say(npc.Name .. " asks something new, answer it or I'll move on")
				local asked = os.clock()
				while S.running and active.Value == npc and gui.OptionFrame.Visible and os.clock() - asked < 15 do task.wait(0.5) end
				if gui.OptionFrame.Visible then known = false break end
			end
		else
			firesignal(gui.ButtonOverlay.MouseButton1Click)
			task.wait(0.4)
		end
	end
	-- Close a chat that is still open. Going back to the default camera also gives back camera and movement.
	if S.running and active.Value == npc then
		active.Value = nil
		lp.PlayerGui.Camera.CamState.Value = "Default"
	end
	return known
end

local function stillActive(name)
	for _, a in ipairs(Stats:Get().Quests.Active) do if a.Name == name then return true end end
	return false
end

local function turnIn(q)
	local npc = workspace.NPCs:FindFirstChild(q.npc)
	local plat = npc and npc:FindFirstChild("Platform")
	if not plat then skip(q.name, "NPC not found", 3600) return end
	say("turning in " .. q.title .. " to " .. q.npc)
	if not goTo(above(plat), 7, q.name, nil, "could not walk to " .. q.npc) then return end
	local before = readQuests()
	-- The first talk can be an intro rather than the hand-in.
	for _ = 1, 3 do
		if not S.running or not stillActive(q.name) then break end
		if not talk(npc) then skip(q.name, q.npc .. " asked something new", 600) break end
		task.wait(2)
	end
	-- One chat can hand in a different finished quest, so count whatever left the list.
	for _, b in ipairs(before) do
		if b.done and not stillActive(b.name) then
			table.insert(S.turnedIn, b.title)
			say("completed " .. b.title)
		end
	end
	if not stillActive(q.name) then
		if cfg.acceptNew then talk(npc) end
	elseif S.running and not skipped(q.name) then
		skip(q.name, q.npc .. " would not take it", 7200)
	end
end

S.turnIn = turnIn

-- Brown Bear has a new quest and one of his next prizes is wanted
function X.askBear(quests)
	if not (cfg.chase and cfg.acceptNew) or skipped("ask Brown Bear") then return false end
	local helps = false
	for item in pairs(X.wanted(quests)) do helps = helps or X.bearPrize(item) ~= nil end
	if not helps then return false end
	local ok, _, state = pcall(function() return Quests:GetPoolState(X.POOL, Stats:Get()) end)
	local npc = workspace.NPCs:FindFirstChild("Brown Bear")
	if not ok or state ~= "New" or not npc then return false end
	S.doing = {}
	say("asking Brown Bear for a quest")
	if walkTo(above(npc.Platform), 7) then talk(npc) end
	if S.running and not S.replan then skip("ask Brown Bear", "asked", 120) end
	return true
end

---------------------------------------------------------------- dispensers
local function isFree(toy)
	return not (toy:FindFirstChild("CostType") or toy:FindFirstChild("CostAmount") or toy:FindFirstChild("TicketCost"))
end

local function readyDispenser()
	for _, name in ipairs(DISPENSERS) do
		local toy = workspace.Toys:FindFirstChild(name)
		if toy and toy:FindFirstChild("Platform") and isFree(toy) and not skipped(name) then
			-- Third result is true when on cooldown or when requirements aren't met.
			local ok, _, _, blocked = pcall(ToyAct.ButtonText, lp, toy)
			if ok and not blocked then
				local _, r = body()
				if r and makePath(r.Position, above(toy.Platform)) then return toy end
				skip(name, "no walkable path", 1800)
			end
		end
	end
end

local function useDispenser(toy)
	say("free pickup: " .. toy.Name)
	if not goTo(above(toy.Platform), 7, toy.Name) then return end
	if ToyAct.Search(lp) ~= toy then skip(toy.Name, "not usable here", 1800) return end
	ToyAct.ButtonEffect(lp, toy)
	skip(toy.Name, "used", 60) -- its real cooldown takes over after this
	table.insert(S.dispensed, toy.Name)
	task.wait(1.5)
	loot(25, 10)
end

---------------------------------------------------------------- shopping and hatching
-- Upgrades in order, one list per slot. Items that are barely better than the one before are left out on purpose.
-- `worth` moves a list forward: walking speed helps with everything, a bigger bag saves trips.
local GEAR = {
	{ worth = 4, "Basic Boots", "Hiking Boots", "Beekeeper's Boots" }, -- +4, +5, +6 walking speed
	{ worth = 4, "Hasty Guard" }, -- 10% faster walking
	{ worth = 2, "Canister", "Mega-Jug", "Compressor", "Elite Barrel", "Port-O-Hive", "Porcelain Port-O-Hive" },
	{ worth = 2, "Belt Pocket", "Belt Bag", "Mondo Belt Bag" },
	{ worth = 1, "Super-Scooper", "Electro-Magnet", "Scissors", "Honey Dipper", "Golden Rake", "Spark Staff", "Porcelain Dipper" },
	{ worth = 1, "Helmet", "Propeller Hat", "Beekeeper's Mask" },
	{ worth = 1, "Looker Guard" },
	{ worth = 1, "Parachute", "Glider" },
	{ worth = 2, "Hive Slot" }, -- room for one more bee, again and again
}
local GEAR_SHOPS = { "BasicShop", "ProShop", "Mountaintop" }

local function packOf(item)
	local amount = item:FindFirstChild("ItemAmount")
	return { Category = item.ItemCategory.Value, Type = item.ItemType.Value, Amount = amount and amount.Value or nil }
end

-- Honey price, or nil if it can't be bought. Second result: items it also costs that we don't have enough of.
-- Never tickets or Robux.
local function honeyPrice(pack)
	local stats = Stats:Get()
	local ok, cost = pcall(function()
		return Packages.CanPurchase(pack, stats) and Packages.CanGive(pack, stats) and Packages.GetCost(pack, stats)
	end)
	if not ok or type(cost) ~= "table" then return nil end
	local total, short = 0, nil
	for _, c in ipairs(cost[1] and cost or { cost }) do
		if type(c.Amount) ~= "number" then return nil end
		if c.Category == "Honey" then
			total += c.Amount
		elseif c.Category == "Eggs" and c.Type ~= "Ticket" and pack.Category ~= "Eggs" then
			if spare(c.Type, true) < c.Amount then short = short or {} short[c.Type] = c.Amount end
		else
			return nil
		end
	end
	return total, short
end

local function findItem(shops, kind)
	for _, name in ipairs(shops) do
		local shop = workspace.Shops:FindFirstChild(name)
		for _, item in ipairs(shop and shop.Items:GetChildren() or {}) do
			local t = item:FindFirstChild("ItemType")
			if t and t.Value == kind then return shop, item end
		end
	end
end

local function emptyCell()
	local comb = lp:FindFirstChild("Honeycomb")
	local cells = comb and comb.Value and comb.Value:FindFirstChild("Cells")
	local best, rank
	for _, c in ipairs(cells and cells:GetChildren() or {}) do
		if c.CellType.Value == "Empty" and not c.CellLocked.Value then
			local n = c.CellY.Value * 100 + c.CellX.Value
			if not rank or n < rank then best, rank = c, n end
		end
	end
	return best
end

local function eggCount() return Stats:Get().Eggs.Basic or 0 end

-- What to buy next: the lowest price, counting what it is worth
local function nextPurchase()
	local best
	table.clear(X.short)
	local function consider(shop, item, label, worth)
		if not shop or skipped("buy " .. label) then return end
		local pack = packOf(item)
		local price, short = honeyPrice(pack)
		if short then
			-- Not enough items for it yet: remember them, so fields that drop them get a nudge
			for name, amount in pairs(price <= 2 * lp.CoreStats.Honey.Value and short or {}) do X.short[name] = math.max(X.short[name] or 0, amount) end
		elseif price and price > 0 and (not best or price / worth < best.score) then
			best = { shop = shop, pack = pack, price = price, label = label, score = price / worth }
		end
	end
	if cfg.buyGear then
		local stats = Stats:Get()
		for _, ladder in ipairs(GEAR) do
			local from = 1
			for i, kind in ipairs(ladder) do
				for _, owned in ipairs({ "Accessories", "Collectors", "Parachutes" }) do
					if table.find(stats[owned] or {}, kind) then from = i + 1 end
				end
			end
			for i = from, #ladder do
				if not skipped("buy " .. ladder[i]) then
					local shop, item = findItem(GEAR_SHOPS, ladder[i])
					consider(shop, item, ladder[i], ladder.worth)
					break
				end
			end
		end
	end
	if cfg.buyEggs and emptyCell() and eggCount() == 0 then
		local shop, item = findItem({ "EggDispenser" }, "Basic")
		consider(shop, item, "Basic Egg", 2)
	end
	return best
end

local function honeyNow() return lp.CoreStats.Honey.Value end

local function buy(want)
	local floor = want.shop:FindFirstChild("Floor") or want.shop:FindFirstChild("Terrain")
	if floor and floor:IsA("ObjectValue") then floor = floor.Value end
	if not floor then skip("buy " .. want.label, "shop not found", 1800) return end
	say("buying " .. want.label .. " for " .. want.price .. " honey")
	walkTo(floor.Position + Vector3.new(0, 3, 0), 5)
	if not S.running or S.replan then return end
	if ShopAct.Search(lp) ~= want.shop then skip("buy " .. want.label, "could not reach the shop", 1800) return end
	-- Check again at the counter: the price or the balance may have changed on the way.
	local price, short = honeyPrice(want.pack)
	if not price or short or price > want.price or price > honeyNow() then return end
	if not Events.ClientCall("ItemPackageEvent", "Purchase", want.pack) then
		skip("buy " .. want.label, "the shop refused", 1800)
		return
	end
	Stats:Update()
	table.insert(S.bought, want.label)
	say("bought " .. want.label)
	task.wait(1)
	if want.pack.Category ~= "Eggs" and want.pack.Category ~= "HiveSlot" and not Packages.PlayerHasEquipped(want.pack, Stats:Get()) then
		if Events.ClientCall("ItemPackageEvent", "Equip", want.pack) then
			want.pack.Mute = false
			Packages.Equip(want.pack, Stats:Get())
		end
	end
end

local function eggToHatch()
	if cfg.hatch and eggCount() > 0 then return "Basic" end
	if cfg.hatchSpecial then
		for _, name in ipairs({ "Silver", "Gold", "Diamond" }) do
			if itemCount(name) > 0 then return name end
		end
	end
end

-- Puts an egg, treat or jelly into a hive cell and updates the game's own copy of the numbers
local function putInHive(x, y, item, amount)
	local left, ok, comb, seen, uses = Events.ClientCall("ConstructHiveCellFromEgg", x, y, item, amount, false, nil)
	if not ok then return false end
	Stats:Set({ "Eggs", item }, left)
	Stats:Set("DiscoveredBees", seen)
	Stats:Set("Honeycomb", comb)
	Stats:Set({ "Totals", "EggUses" }, uses)
	require(RS.GateManager).UpdateGateColors()
	return true
end

local function weakestBee(kind)
	local x, y, low
	for cx, column in pairs(Stats:Get().Honeycomb or {}) do
		for cy, bee in pairs(column) do
			-- Asking for a kind means it will be replaced, so gifted ones are left out
			if type(bee) == "table" and bee.Type and (not kind or bee.Type == kind and not BeeStats.HasTrait(bee, "Gifted")) and (not low or (bee.Lvl or 1) < low) then
				x, y, low = tonumber((tostring(cx):gsub("%D", ""))), tonumber((tostring(cy):gsub("%D", ""))), bee.Lvl or 1
			end
		end
	end
	return x, y
end

-- Gives something to the weakest bee (of one kind, if asked). Returns how many were used.
local function giveBee(home, name, amount, kind)
	local x, y = weakestBee(kind)
	if not x or amount < 1 or not walkTo(above(home.Platform), 6) then return 0 end
	say("giving " .. amount .. " " .. name .. " to the weakest bee")
	if not putInHive(x, y, name, amount) then skip("feeding", "the hive refused", 600) return 0 end
	S.used += amount
	task.wait(1)
	return amount
end

-- Royal Jelly turns a bee into a random other one, so only plain Basic Bees get it.
-- The switch asks for it outright, so this does not wait for later quests like other items do.
function X.jellyReady()
	return cfg.jelly and not skipped("feeding") and spare("RoyalJelly", true) > 0 and weakestBee("Basic") ~= nil
end
function X.useJelly(home)
	local x, y = weakestBee("Basic")
	if giveBee(home, "RoyalJelly", 1, "Basic") < 1 then return end
	local column = (Stats:Get().Honeycomb or {})["x" .. x]
	local bee = column and column["y" .. y]
	say("Royal Jelly made a " .. tostring(bee and bee.Type or "new") .. " Bee")
end

---------------------------------------------------------------- items for quests
local budget = {} -- uses still allowed per task, so a slow progress update can never waste items

-- First quest task that can be moved on with an item we own
local function questItem(quests)
	for q, t, have, need, i in todo(quests) do
		local name = t.Type == "Use Items" and t.Item or t.Type == "Feed Treats" and "Treat" or t.Type == "Use Gumdrops" and "Gumdrops"
		if name then
			local key = q.name .. "/" .. i
			budget[key] = budget[key] or math.ceil(need - have)
			local amount = math.min(budget[key], spare(name, true))
			local def = EggTypes.Get(name)
			local how = name == "RoyalJelly" and "jelly" or def and def.TreatValue and "treat"
				or (table.find(FIELD_ITEMS, name) or table.find(BAG_ITEMS, name)) and "field"
			-- Royal Jelly replaces the bee for good, so only a plain Basic Bee may get it
			if how == "jelly" and not weakestBee("Basic") then how = nil end
			if name == "Micro-Converter" and pollen() <= 0 then how = nil end
			if how and amount > 0 and not skipped("item " .. name) and not (how ~= "field" and skipped("feeding")) then
				return { key = key, name = name, amount = amount, how = how, title = q.title, quest = q.name, step = i }
			end
		end
	end
end

local function useQuestItem(home, job)
	say("using " .. job.name .. " for " .. job.title)
	local used = 0
	if job.how == "treat" then
		used = giveBee(home, job.name, job.amount)
	elseif job.how == "jelly" then
		used = giveBee(home, job.name, 1, "Basic")
	else
		local _, r = body()
		if not r then return end
		local near, dist
		for _, z in fields() do
			local d = flat(z.Position, r.Position)
			if (not dist or d < dist) and (inZone(z, r.Position, 0) or makePath(r.Position, z.Position + Vector3.new(0, 4, 0))) then near, dist = z, d end
		end
		if not near or not inZone(near, r.Position, 0) and not walkTo(near.Position + Vector3.new(0, 4, 0), 12) then
			if S.running and not S.replan then skip("item " .. job.name, "no field to use it in", 600) end
			return
		end
		local t0 = os.clock()
		while S.running and not S.replan and used < job.amount and os.clock() - t0 < 60 do
			if useItem(job.name, true) then used += 1 end
			task.wait(1)
		end
		if used == 0 and S.running and not S.replan then skip("item " .. job.name, "still on cooldown", 120) end
	end
	budget[job.key] -= used
	Stats:Update()
end
S.questItem, S.useQuestItem = questItem, useQuestItem

local function hatch(home, cell, egg)
	say("hatching a " .. egg .. " Egg")
	if not walkTo(above(home.Platform), 6) then return end
	if not putInHive(cell.CellX.Value, cell.CellY.Value, egg, 1) then skip("hatching", "the hive refused", 600) return end
	S.hatched += 1
	task.wait(1)
	say("hatched " .. tostring(cell.CellType.Value):gsub("Bee$", " Bee"))
end

---------------------------------------------------------------- main loop
local fails = {}
local function anythingOn()
	for k, v in pairs(BEHAVIOUR) do
		if v == false and cfg[k] then return true end
	end
	return next(cfg.mobs) ~= nil
end

local function rest(message)
	if S.status ~= message then say(message) end
	for _ = 1, 10 do
		if not S.running or S.replan then return end
		task.wait(1)
	end
end

-- Remember which quests the next action is for. Going home keeps the last ones, since that bag is for them.
local function focus(list) S.doing = list or {} end

local function cycle()
	S.replan = false
	if not anythingOn() and not S.goHome then
		rest("nothing is on yet, pick something in Auto")
		return
	end
	local home = platform(lp)
	if not home then
		if not claimHive() then task.wait(5) end
		return
	end
	local hp = body()
	if hp and hp.Health < hp.MaxHealth * cfg.retreat / 100 then recover(home) return end
	if S.goHome or bagFull() then
		S.goHome = false
		if pollen() > 0 then
			if not useBagItems(home) then convert(home) end
			return
		end
	end

	local quests = readQuests()
	if cfg.turnIn then
		for _, q in ipairs(quests) do
			if q.done and not cfg.off[q.name] and not skipped(q.name) then focus({ { name = q.name } }) turnIn(q) return end
		end
	end
	if X.askBear(quests) then return end
	local egg = not skipped("hatching") and eggToHatch()
	local cell = egg and emptyCell()
	if cell then focus() hatch(home, cell, egg) return end
	local job = cfg.questItems and questItem(quests)
	if job then focus({ { name = job.quest, step = job.step } }) useQuestItem(home, job) return end
	if X.jellyReady() then focus() X.useJelly(home) return end
	if cfg.feed and spare("Treat") > 0 and not skipped("feeding") then focus() giveBee(home, "Treat", spare("Treat")) return end
	local want = nextPurchase()
	S.want = want
	if want and want.price <= honeyNow() then focus() buy(want) return end
	if cfg.dispensers then
		local toy = readyDispenser()
		if toy then focus() useDispenser(toy) return end
	end

	local sticker = X.nextSticker()
	if sticker then focus() X.takeSticker(sticker) return end
	local bloom = X.nextBloom()
	if bloom then focus(select(2, X.petalNeed())) X.popBloom(bloom) return end
	local mob = readySpawner()
	if mob then focus() hunt(home, mob) return end
	if not cfg.farm then
		focus()
		local h = body()
		local hurt = next(cfg.mobs) and h and h.Health < h.MaxHealth * 0.8
		rest(hurt and "healing before the next hunt" or "waiting for something to do")
		return
	end

	local zone = pickField(quests, above(home.Platform))
	if not zone then
		focus()
		rest("nothing to walk to right now, checking again soon")
		return
	end
	S.plan = { field = zone.Name }
	focus(select(3, scoreField(zone, quests)))
	say("walking to " .. zone.Name)
	if walkTo(zone.Position + Vector3.new(0, 4, 0), 14) then
		fails[zone.Name] = nil
		say("collecting in " .. zone.Name)
		farm(zone, home)
	elseif S.running and not S.replan then
		fails[zone.Name] = (fails[zone.Name] or 0) + 1
		if fails[zone.Name] >= 3 then
			fails[zone.Name] = nil
			skip(zone.Name, "kept getting stuck", 900)
		end
	end
end

local function start()
	S.running = true
	if S.working then return end
	S.working = true
	task.spawn(function()
		while S.running and S.alive do
			local ok, err = pcall(cycle)
			clearPath()
			if not ok then
				say("error: " .. tostring(err))
				S.running = false
			end
			task.wait(0.3)
		end
		S.working = false
		if S.alive and not S.status:find("^error") then say("stopped") end
	end)
end

local function stop()
	S.running = false
	local c = lp.Character
	local h, r = c and c:FindFirstChildOfClass("Humanoid"), c and c:FindFirstChild("HumanoidRootPart")
	if h and r then h:MoveTo(r.Position) end
end
S.start, S.stop = start, stop

---------------------------------------------------------------- Discord
-- Posts to your own webhook. The link lives in the settings file on this PC and nowhere else.
local D = { queue = {}, state = "" }
S.discord = D
D.KINDS = {
	{ "^completed ", "noteQuests" }, { "^bought ", "noteBuys" }, { "^hatched ", "noteBuys" },
	{ "^error", "noteTrouble" },
}

-- Only real Discord webhook links, so the messages can't end up anywhere else
function D.valid(url)
	local host = url:match("^https://([%w%.]+)/api/webhooks/%d+/[%w_%-]+$")
	return host ~= nil and table.find({ "discord.com", "discordapp.com", "ptb.discord.com", "canary.discord.com" }, host) ~= nil
end

-- Returns true, or false with a reason and whether trying again later makes sense
function D.post(title, text)
	local send = request or http_request
	if not send then return false, "This executor can't send web requests", false end
	local ok, res = pcall(send, {
		Url = cfg.hook, Method = "POST", Headers = { ["Content-Type"] = "application/json" },
		Body = Http:JSONEncode({
			username = "Auto Quest", allowed_mentions = { parse = {} },
			embeds = { { title = title, description = text:sub(1, 3500), color = tonumber(cfg.lineColor, 16), timestamp = DateTime.now():ToIsoDate() } },
		}),
	})
	local code = ok and type(res) == "table" and tonumber(res.StatusCode) or 0
	if code >= 200 and code < 300 then return true end
	if code == 401 or code == 403 or code == 404 then return false, "Discord doesn't know this webhook", false end
	if code == 429 then return false, "Discord asked to slow down", true end
	return false, code == 0 and "Couldn't reach Discord" or "Discord answered " .. code, code == 0 or code >= 500
end

function S.tell(msg)
	if cfg.hook == "" then return end
	for _, kind in ipairs(D.KINDS) do
		if cfg[kind[2]] and msg:find(kind[1]) then
			table.insert(D.queue, msg:sub(1, 1):upper() .. msg:sub(2))
			if #D.queue > 25 then table.remove(D.queue, 1) end
			return
		end
	end
end

-- Things that happen close together go out as one message
task.spawn(function()
	local pause, lastReport = 5, os.clock()
	while S.alive do
		task.wait(pause)
		pause = 5
		if cfg.hook == "" or cfg.report == 0 or not S.running then lastReport = math.max(lastReport, os.clock() - cfg.report * 60) end
		if cfg.hook ~= "" then
			local sent, why, again = true, nil, nil
			if #D.queue > 0 then
				local n = #D.queue
				sent, why, again = D.post("Auto Quest", table.concat(D.queue, "\n", 1, n))
				if sent or not again then for _ = 1, n do table.remove(D.queue, 1) end end
			elseif cfg.report > 0 and S.running and S.summary and os.clock() - lastReport >= cfg.report * 60 then
				lastReport = os.clock()
				sent, why, again = D.post("Summary", S.summary())
			end
			if not sent then D.state, pause = why, again and 60 or 5 elseif #D.queue == 0 and D.state ~= "" then D.state = "" end
		end
	end
end)

---------------------------------------------------------------- menu (styled after Roster)
local function buildMenu()
	local C = {
		ground = Color3.fromHex("0A0A0A"), panel = Color3.fromHex("111111"), island = Color3.fromHex("141414"),
		field = Color3.fromHex("191919"), raised = Color3.fromHex("222222"), edge = Color3.fromHex("6E6E6E"),
		ink = Color3.fromHex("EDEDED"), soft = Color3.fromHex("B0B0B0"), faint = Color3.fromHex("949494"),
		accent = Color3.fromHex("F5F5F5"), onAccent = Color3.fromHex("0A0A0A"), white = Color3.new(1, 1, 1),
		good = Color3.fromHex("4ADE80"), attention = Color3.fromHex("FB923C"),
	}
	local LINE, HOVER, PICKED = 0.89, 0.93, 0.91 -- transparency of white over the panel

	local FAMILY = "rbxasset://fonts/families/BuilderSans.json"
	local BODY = Font.new(FAMILY, Enum.FontWeight.Regular)
	local MEDIUM = Font.new(FAMILY, Enum.FontWeight.Medium)
	local SEMI = Font.new(FAMILY, Enum.FontWeight.SemiBold)

	local function make(class, parent, props)
		local o = Instance.new(class)
		if o:IsA("GuiObject") then o.BorderSizePixel = 0 end
		if o:IsA("Frame") then o.BackgroundTransparency = 1 end
		if o:IsA("TextLabel") or o:IsA("TextButton") then
			o.FontFace, o.TextSize, o.TextColor3, o.BackgroundTransparency = BODY, 15, C.ink, 1
			if o:IsA("TextLabel") then
				o.TextXAlignment, o.TextTruncate = Enum.TextXAlignment.Left, Enum.TextTruncate.AtEnd
			else
				o.AutoButtonColor = false
			end
		end
		for k, v in pairs(props or {}) do o[k] = v end
		o.Parent = parent
		return o
	end
	local function round(o, px) make("UICorner", o, { CornerRadius = UDim.new(0, px) }) return o end
	local function outline(o, color, transparency, width)
		return make("UIStroke", o, {
			Color = color or C.white, Transparency = transparency or LINE, Thickness = width or 1,
			ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		})
	end
	local function fill(color) return { BackgroundColor3 = color, BackgroundTransparency = 0 } end
	local function box(parent, color, px, props)
		local o = round(make("Frame", parent, fill(color)), px)
		for k, v in pairs(props or {}) do o[k] = v end
		return o
	end
	local function hoverable(b, idle)
		local over = false
		local function paint() b.BackgroundTransparency = over and HOVER or idle and idle() or 1 end
		b.BackgroundColor3 = C.white
		b.MouseEnter:Connect(function() over = true paint() end)
		b.MouseLeave:Connect(function() over = false paint() end)
		return paint
	end

	local W, H = 476, 490
	local gui = make("ScreenGui", lp:WaitForChild("PlayerGui"), {
		Name = "AutoQuestMenu", ResetOnSpawn = false, DisplayOrder = 50, ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	})
	S.gui = gui
	local scale = math.clamp(workspace.CurrentCamera.ViewportSize.Y / 860, 0.7, 1)

	local win = box(gui, C.ground, 16, { Size = UDim2.fromOffset(W, H), AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 14, 1, -14), Active = true })
	local winScale = make("UIScale", win, { Scale = scale })
	outline(win)
	local glass = { win } -- surfaces that follow the see-through setting

	-- The small version: what it is doing, for which quest, and how full the bag is. Drag it anywhere, click to open the menu.
	local pill = round(make("TextButton", gui, {
		Size = UDim2.fromOffset(270, 62), AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 14, 1, -14), Visible = false,
		BackgroundColor3 = C.ground, BackgroundTransparency = 0, Text = "",
	}), 16)
	table.insert(glass, pill)
	local pillScale = make("UIScale", pill, { Scale = scale })
	outline(pill)
	local pillDot = box(pill, C.good, 4, { Size = UDim2.fromOffset(8, 8), Position = UDim2.fromOffset(16, 14) })
	local pillText = make("TextLabel", pill, { FontFace = SEMI, Position = UDim2.fromOffset(34, 8), Size = UDim2.new(1, -48, 0, 19) })
	local pillNote = make("TextLabel", pill, { TextSize = 13, TextColor3 = C.soft, Position = UDim2.fromOffset(34, 27), Size = UDim2.new(1, -48, 0, 16) })
	local pillBar = box(box(pill, C.raised, 2, { Position = UDim2.fromOffset(34, 49), Size = UDim2.new(1, -50, 0, 4) }), C.accent, 2, { Size = UDim2.fromScale(0, 1) })

	-- Puts the window or the pill at a spot, always fully on screen
	local function moveTo(frame, x, y)
		local size, area = frame.Size, gui.AbsoluteSize
		local w, h = size.X.Offset * winScale.Scale, size.Y.Offset * winScale.Scale
		frame.Position = UDim2.new(0, math.clamp(x, 0, math.max(0, area.X - w)), 1, math.clamp(y, math.min(0, h - area.Y), 0))
	end
	local function placePill() -- where you left it, or else where the window is
		moveTo(pill, tonumber(cfg.pill.x) or win.Position.X.Offset, tonumber(cfg.pill.y) or win.Position.Y.Offset)
	end
	local function setShown(on)
		if not on then placePill() end
		win.Visible, pill.Visible = on, not on
	end

	-- Drag `frame` by `handle`; the spot is kept in cfg[key]. A press that hardly moves counts as a click.
	local conns = {}
	local function draggable(handle, frame, key, click)
		local from, origin, moved
		handle.InputBegan:Connect(function(i)
			if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
				from, origin, moved = i.Position, frame.Position, false
			end
		end)
		table.insert(conns, UIS.InputChanged:Connect(function(i)
			if from and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
				local d = i.Position - from
				moved = moved or d.Magnitude > 5
				if moved then moveTo(frame, origin.X.Offset + d.X, origin.Y.Offset + d.Y) end
			end
		end))
		table.insert(conns, UIS.InputEnded:Connect(function(i)
			if from and (i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch) then
				from = nil
				if moved then
					cfg[key] = { x = frame.Position.X.Offset, y = frame.Position.Y.Offset }
					save()
				elseif click then
					click()
				end
			end
		end))
	end
	draggable(pill, pill, "pill", function() setShown(true) end)

	-- Title bar: tabs, start/stop, hide
	local head = make("Frame", win, { Size = UDim2.new(1, 0, 0, 56), Active = true })
	draggable(head, win, "pos")
	local hideBtn = round(make("TextButton", head, { Text = "", Size = UDim2.fromOffset(32, 32), Position = UDim2.new(1, -42, 0, 12) }), 16)
	hoverable(hideBtn)
	box(hideBtn, C.soft, 1, { Size = UDim2.fromOffset(11, 2), Position = UDim2.new(0.5, -5, 0.5, -1) })
	hideBtn.MouseButton1Click:Connect(function() setShown(false) end)

	local island = box(head, C.island, 22, {
		Size = UDim2.fromOffset(0, 44), AutomaticSize = Enum.AutomaticSize.X,
		Position = UDim2.fromOffset(12, 6),
	})
	outline(island)
	table.insert(glass, island)
	make("UIPadding", island, { PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4), PaddingTop = UDim.new(0, 4) })
	make("UIListLayout", island, { FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder })

	local runBtn = round(make("TextButton", head, {
		FontFace = SEMI, TextSize = 15, TextColor3 = C.onAccent, BackgroundColor3 = C.accent, BackgroundTransparency = 0,
		Size = UDim2.fromOffset(72, 36), Position = UDim2.new(1, -122, 0, 10),
	}), 18)
	runBtn.MouseButton1Click:Connect(function() if S.running then stop() else start() end end)

	local pages, tabs, current = {}, {}, "Status"
	local refreshQuests, refreshFields, refreshAuto, refreshSoon
	local function showTab(name)
		current = name
		for n, p in pairs(pages) do
			local on = n == name
			p.Visible = on
			tabs[n].BackgroundTransparency, tabs[n].BackgroundColor3 = on and 0 or 1, on and C.accent or C.white
			tabs[n].TextColor3 = on and C.onAccent or C.soft
		end
		if name == "Quests" then refreshQuests() refreshSoon() elseif name == "Fields" then refreshFields() elseif name == "Auto" then refreshAuto() end
	end
	for i, name in ipairs({ "Status", "Auto", "Quests", "Fields", "Settings" }) do
		-- Every tab keeps its width, so nothing moves under the mouse when switching
		local b = round(make("TextButton", island, { Text = name, FontFace = SEMI, Size = UDim2.fromOffset(0, 36), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = i }), 18)
		make("UIPadding", b, { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12) })
		tabs[name] = b
		b.MouseEnter:Connect(function() if current ~= name then b.TextColor3 = C.ink end end)
		b.MouseLeave:Connect(function() if current ~= name then b.TextColor3 = C.soft end end)
		b.MouseButton1Click:Connect(function() showTab(name) end)

		pages[name] = make("ScrollingFrame", win, {
			Position = UDim2.fromOffset(14, 64), Size = UDim2.new(1, -22, 1, -76), BackgroundTransparency = 1,
			ScrollBarThickness = 4, ScrollBarImageColor3 = C.white, ScrollBarImageTransparency = 0.85,
			CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
		})
		make("UIListLayout", pages[name], { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder })
		make("UIPadding", pages[name], { PaddingLeft = UDim.new(0, 2), PaddingTop = UDim.new(0, 2), PaddingBottom = UDim.new(0, 4) })
	end



	-- Shared pieces
	local FULL = UDim2.new(1, -12, 0, 0)
	local function card(page, order)
		local c = box(page, C.panel, 14, { Size = FULL, AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = order })
		table.insert(glass, c)
		make("UIPadding", c, { PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4), PaddingTop = UDim.new(0, 4), PaddingBottom = UDim.new(0, 4) })
		make("UIListLayout", c, { SortOrder = Enum.SortOrder.LayoutOrder })
		return c
	end
	-- A card under a title that opens and closes. `summary` is the short text on the right.
	local summaries = {}
	local function group(page, order, title, open, summary)
		local b = round(make("TextButton", page, { Text = "", Size = UDim2.new(1, -12, 0, 40), LayoutOrder = order }), 12)
		hoverable(b)
		make("TextLabel", b, { Text = title, FontFace = SEMI, TextSize = 16, Position = UDim2.fromOffset(16, 0), Size = UDim2.new(0.6, 0, 1, 0) })
		local side = make("TextLabel", b, { Text = "", TextSize = 14, TextColor3 = C.soft, Position = UDim2.new(0.6, 0, 0, 0), Size = UDim2.new(0.4, -40, 1, 0), TextXAlignment = Enum.TextXAlignment.Right })
		local arrow = make("TextLabel", b, { Text = "›", TextSize = 22, TextColor3 = C.soft, Position = UDim2.new(1, -32, 0.5, -10), Size = UDim2.fromOffset(20, 20), TextXAlignment = Enum.TextXAlignment.Center })
		local c = card(page, order + 1)
		local function paint() c.Visible, arrow.Rotation = open, open and 90 or 0 end
		b.MouseButton1Click:Connect(function() open = not open paint() end)
		if summary then table.insert(summaries, function() side.Text = summary() end) end
		paint()
		return c
	end
	local function count(list, extra) -- how many switches are on
		local n = 0
		for _, key in ipairs(extra or {}) do if cfg[key] then n += 1 end end
		for _ in pairs(list) do n += 1 end
		return n > 0 and n .. " on" or "Off"
	end

	local function switch(row)
		local track = box(row, C.raised, 12, { Size = UDim2.fromOffset(40, 24), AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0) })
		local edge = outline(track, C.edge, 0, 1.5)
		local thumb = box(track, C.soft, 8, { Size = UDim2.fromOffset(16, 16), Position = UDim2.fromOffset(4, 4) })
		return function(on)
			track.BackgroundColor3 = on and C.accent or C.raised
			edge.Enabled = not on
			thumb.BackgroundColor3 = on and C.onAccent or C.soft
			thumb.Position = UDim2.fromOffset(on and 20 or 4, 4)
		end
	end

	-- Status page: what it is doing, three big numbers, then whatever has happened so far
	local function short(n)
		for _, u in ipairs({ { 1e12, "T" }, { 1e9, "B" }, { 1e6, "M" }, { 1e3, "K" } }) do
			if n >= u[1] then return (("%.1f"):format(n / u[1]):gsub("%.0$", "")) .. u[2] end
		end
		return tostring(math.floor(n))
	end
	-- "Collect 1,000,000 Pollen from the Clover Field." -> "1M Pollen from the Clover Field"
	local function brief(text)
		text = text:gsub("%d[%d,]*", function(n)
			local v = tonumber((n:gsub(",", "")))
			return v and v >= 10000 and short(v) or n
		end)
		return (text:gsub("^Collect (%d)", "%1"):gsub("%.$", ""))
	end
	local function bearFace(parent, who)
		local face = box(parent, Color3.fromHex("3A3A3A"), 17, { Size = UDim2.fromOffset(34, 34), Position = UDim2.fromOffset(12, 10) })
		local ok, bear = pcall(function() return require(RS.Gui.QuestMenu.NPCIcons).Make(who) end)
		if ok and bear then
			bear.AnchorPoint, bear.Position, bear.Size = Vector2.new(0.5, 0.5), UDim2.fromScale(0.5, 0.5), UDim2.fromOffset(30, 30)
			bear.BackgroundTransparency, bear.Parent = 1, face
		else
			make("TextLabel", face, { Text = who:sub(1, 1), FontFace = SEMI, Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center })
		end
		return face
	end
	-- Quests being worked on that are still there: { quest, step, text, progress }
	local function working()
		local out = {}
		for _, d in ipairs(S.running and S.doing or {}) do
			for _, q in ipairs(S.quests) do
				if q.name == d.name then
					local p = d.step and q.progress[d.step]
					table.insert(out, {
						quest = q, text = d.step and brief(taskText(q.tasks[d.step])) or "Turning it in to " .. tostring(q.npc),
						progress = p and tonumber(p[2]) and tonumber(p[3]) and short(p[2]) .. " / " .. short(p[3]) or "",
					})
				end
			end
		end
		return out
	end

	local now = make("Frame", card(pages.Status, 1), { Size = UDim2.new(1, 0, 0, 82) })
	local nowDot = box(now, C.good, 4, { Size = UDim2.fromOffset(8, 8), Position = UDim2.fromOffset(14, 19) })
	local statusText = make("TextLabel", now, { FontFace = SEMI, TextSize = 17, Position = UDim2.fromOffset(32, 12), Size = UDim2.new(1, -44, 0, 22) })
	make("TextLabel", now, { Text = "Bag", TextSize = 14, TextColor3 = C.soft, Position = UDim2.fromOffset(14, 42), Size = UDim2.fromOffset(80, 18) })
	local bagText = make("TextLabel", now, { TextSize = 14, TextColor3 = C.soft, Position = UDim2.new(0.5, 0, 0, 42), Size = UDim2.new(0.5, -14, 0, 18), TextXAlignment = Enum.TextXAlignment.Right })
	local bagBar = box(box(now, C.raised, 3, { Position = UDim2.fromOffset(14, 66), Size = UDim2.new(1, -28, 0, 6) }), C.accent, 3, { Size = UDim2.fromScale(0, 1) })

	-- The quests this is for, with the task and how far along it is
	local workCard, workRows = card(pages.Status, 2), {}
	make("UIPadding", make("TextLabel", workCard, { Text = "Working on", TextSize = 14, TextColor3 = C.soft, Size = UDim2.new(1, 0, 0, 26), LayoutOrder = 0 }), { PaddingLeft = UDim.new(0, 14) })
	local function refreshWork(list)
		workCard.Visible = #list > 0
		local live = {}
		for i, w in ipairs(list) do
			local row = workRows[w.quest.name]
			live[w.quest.name] = true
			if not row then
				local f = make("Frame", workCard, { Size = UDim2.new(1, 0, 0, 54) })
				bearFace(f, tostring(w.quest.npc))
				row = {
					frame = f,
					title = make("TextLabel", f, { FontFace = MEDIUM, Position = UDim2.fromOffset(58, 8), Size = UDim2.new(1, -72, 0, 19) }),
					note = make("TextLabel", f, { TextSize = 14, TextColor3 = C.soft, Position = UDim2.fromOffset(58, 28), Size = UDim2.new(1, -184, 0, 17) }),
					progress = make("TextLabel", f, { TextSize = 14, TextColor3 = C.soft, Position = UDim2.new(1, -124, 0, 28), Size = UDim2.fromOffset(110, 17), TextXAlignment = Enum.TextXAlignment.Right }),
				}
				workRows[w.quest.name] = row
			end
			row.frame.LayoutOrder, row.title.Text, row.note.Text, row.progress.Text = i, w.quest.title, w.text, w.progress
		end
		for name, row in pairs(workRows) do
			if not live[name] then row.frame:Destroy() workRows[name] = nil end
		end
	end

	local BIG = {
		{ "Honey made", function() return short(S.honey) end },
		{ "Per hour", function() return S.active > 60 and short(S.honey / S.active * 3600) or "..." end },
		{ "Running for", function() return ("%d:%02d:%02d"):format(S.active // 3600, S.active % 3600 // 60, S.active % 60) end },
	}
	local bigCard = make("Frame", card(pages.Status, 3), { Size = UDim2.new(1, 0, 0, 62) })
	for i, stat in ipairs(BIG) do
		stat.label = make("TextLabel", bigCard, { FontFace = SEMI, TextSize = 20, Position = UDim2.new((i - 1) / 3, 14, 0, 9), Size = UDim2.new(1 / 3, -18, 0, 24) })
		make("TextLabel", bigCard, { Text = stat[1], TextSize = 14, TextColor3 = C.soft, Position = UDim2.new((i - 1) / 3, 14, 0, 34), Size = UDim2.new(1 / 3, -18, 0, 18) })
	end

	-- Rows with nothing to tell stay hidden
	local STATS = {
		{ "Saving for", function() return S.want and S.want.label .. ", " .. short(S.want.price) or 0 end },
		{ "Last bought", function() return S.bought[#S.bought] or 0 end },
		{ "Quests turned in", function() return #S.turnedIn end },
		{ "Eggs hatched", function() return S.hatched end },
		{ "Mobs beaten", function() S.kills = killTotal() - killsBefore return S.kills end },
		{ "Stickers found", function() return S.stickers end },
		{ "Items used", function() return S.used end },
		{ "Free pickups", function() return #S.dispensed end },
		{ "Trips to the hive", function() return S.trips end },
	}
	function S.summary()
		local lines, titles = { "**Now:** " .. S.status }, {}
		for _, w in ipairs(working()) do table.insert(titles, w.quest.title) end
		if #titles > 0 then table.insert(lines, "**Working on:** " .. table.concat(titles, ", ")) end
		for _, list in ipairs({ BIG, STATS }) do
			for _, stat in ipairs(list) do
				local v = stat[2]()
				if v ~= 0 then table.insert(lines, "**" .. stat[1] .. ":** " .. tostring(v)) end
			end
		end
		return table.concat(lines, "\n")
	end
	local statCard = card(pages.Status, 4)
	for i, stat in ipairs(STATS) do
		stat.row = make("Frame", statCard, { Size = UDim2.new(1, 0, 0, 32), LayoutOrder = i })
		make("TextLabel", stat.row, { Text = stat[1], TextColor3 = C.soft, Position = UDim2.fromOffset(14, 0), Size = UDim2.new(0.5, -14, 1, 0) })
		stat.label = make("TextLabel", stat.row, { FontFace = MEDIUM, Position = UDim2.new(0.5, 0, 0, 0), Size = UDim2.new(0.5, -14, 1, 0), TextXAlignment = Enum.TextXAlignment.Right })
	end

	local keyHint = make("TextLabel", pages.Status, { TextSize = 14, TextColor3 = C.faint, Size = UDim2.new(1, -12, 0, 20), LayoutOrder = 5 })

	-- Quests page: rows like Roster's account list, the switch includes or ignores a quest
	local questCard, questRows = card(pages.Quests, 1), {}

	function refreshQuests()
		local live, busy = {}, {}
		for _, w in ipairs(working()) do busy[w.quest.name] = w.text end
		for order, q in ipairs(S.quests) do
			live[q.name] = true
			local row = questRows[q.name]
			if not row then
				local b = round(make("TextButton", questCard, { Size = UDim2.new(1, 0, 0, 54), Text = "" }), 12)
				hoverable(b)
				local face = bearFace(b, tostring(q.npc))
				row = {
					button = b, face = face, set = switch(b),
					dot = box(face, C.good, 5, { Size = UDim2.fromOffset(10, 10), Position = UDim2.new(1, -9, 1, -9), ZIndex = 5 }),
					title = make("TextLabel", b, { FontFace = MEDIUM, Position = UDim2.fromOffset(58, 8), Size = UDim2.new(1, -176, 0, 19) }),
					note = make("TextLabel", b, { TextSize = 14, TextColor3 = C.soft, Position = UDim2.fromOffset(58, 28), Size = UDim2.new(1, -176, 0, 17) }),
					state = make("TextLabel", b, { TextSize = 14, TextColor3 = C.soft, Position = UDim2.new(1, -116, 0, 0), Size = UDim2.new(0, 52, 1, 0), TextXAlignment = Enum.TextXAlignment.Right }),
				}
				outline(row.dot, C.panel, 0, 2)
				questRows[q.name] = row
				b.MouseButton1Click:Connect(function()
					cfg.off[q.name] = not cfg.off[q.name] and true or nil
					S.replan = true
					save()
					refreshQuests()
				end)
			end
			local off, why = cfg.off[q.name], skipped(q.name)
			row.button.LayoutOrder = order
			row.title.Text = q.title
			row.title.TextColor3 = off and C.faint or C.ink
			row.face.BackgroundTransparency = off and 0.6 or 0
			row.note.Text = q.done and (why or "Turn in to " .. tostring(q.npc)) or busy[q.name] or brief(q.nextTask or "")
			row.dot.Visible = busy[q.name] ~= nil
			row.state.Text = off and "Off" or q.done and (why and "Stuck" or "Ready") or math.floor(q.pct * 100) .. "%"
			row.state.TextColor3 = not off and q.done and (why and C.attention or C.good) or C.soft
			row.set(not off)
		end
		for name, row in pairs(questRows) do
			if not live[name] then row.button:Destroy() questRows[name] = nil end
		end
	end

	-- Below the quests: where wanted items come from, then what the next quests will need
	local soonCard, soonRows = group(pages.Quests, 2, "Items to get", true), {}
	local function itemName(name)
		local def = EggTypes.Get(name)
		return def and (def.PluralDisplayName or def.DisplayName) or name
	end
	local function source(name)
		local from = {}
		for _, q in ipairs(S.quests) do
			local n = X.rewardAmount(Quests:Get(q.name), name)
			if n then table.insert(from, n .. " from " .. q.title) end
		end
		local away, n = X.bearPrize(name)
		if away then table.insert(from, n .. " after " .. away .. " Brown Bear quest" .. (away == 1 and "" or "s")) end
		return #from > 0 and table.concat(from, ", ") or "Picked up along the way"
	end
	function refreshSoon()
		local list = {}
		for name, w in pairs(X.wanted(S.quests)) do
			table.insert(list, { name = itemName(name), rank = 1, count = math.floor(w.have) .. " / " .. w.need, note = source(name) })
		end
		for _, e in ipairs(X.upcoming()) do
			if e.kind == "save" then
				table.insert(list, { name = itemName(e.item), rank = 2, count = itemCount(e.item) .. " / " .. e.amount, note = "Save up for " .. e.title .. ", " .. e.npc })
			elseif e.kind == "later" then
				table.insert(list, { name = itemName(e.item), rank = 3, count = tostring(e.amount), note = "Counts once you take " .. e.title })
			else
				table.insert(list, { name = "Sticker: " .. e.item, rank = 4, count = "", note = "For " .. e.title .. ", " .. e.npc })
			end
		end
		table.sort(list, function(a, b) if a.rank ~= b.rank then return a.rank < b.rank end return a.name < b.name end)
		for i = 1, math.max(#list, #soonRows) do
			local row, e = soonRows[i], list[i]
			if not row then
				local f = make("Frame", soonCard, { Size = UDim2.new(1, 0, 0, 48), LayoutOrder = i })
				row = {
					frame = f,
					name = make("TextLabel", f, { FontFace = MEDIUM, Position = UDim2.fromOffset(14, 6), Size = UDim2.new(1, -128, 0, 18) }),
					note = make("TextLabel", f, { TextSize = 14, TextColor3 = C.soft, Position = UDim2.fromOffset(14, 25), Size = UDim2.new(1, -28, 0, 17) }),
					count = make("TextLabel", f, { TextSize = 14, TextColor3 = C.soft, Position = UDim2.new(1, -114, 0, 6), Size = UDim2.fromOffset(100, 18), TextXAlignment = Enum.TextXAlignment.Right }),
				}
				soonRows[i] = row
			end
			row.frame.Visible = e ~= nil
			if e then row.name.Text, row.note.Text, row.count.Text = e.name, e.note, e.count end
		end
	end

	-- Fields page: two columns of tiles, one can be picked
	local grid = make("Frame", pages.Fields, { Size = FULL, AutomaticSize = Enum.AutomaticSize.Y })
	make("UIGridLayout", grid, { CellSize = UDim2.new(0.5, -5, 0, 52), CellPadding = UDim2.fromOffset(8, 8), SortOrder = Enum.SortOrder.LayoutOrder })
	make("UIPadding", grid, { PaddingLeft = UDim.new(0, 1), PaddingTop = UDim.new(0, 1), PaddingBottom = UDim.new(0, 1) })
	local tiles = {}
	function refreshFields()
		for name, t in pairs(tiles) do
			local on = cfg.field == name
			t.paint()
			t.edge.Color, t.edge.Enabled = C.accent, on
			if name == "" then
				t.note.Text = "Best for your quests"
			else
				local _, helps = scoreField(t.zone, S.quests)
				local mob = X.guarded(t.zone)
				local why = mob and mob .. " is too strong" or skipped(name)
				t.note.Text = why and why:sub(1, 1):upper() .. why:sub(2) or helps > 0 and "Helps " .. helps .. (helps == 1 and " task" or " tasks") or "No quest needs it"
				t.note.TextColor3 = why and C.attention or helps > 0 and C.soft or C.faint
			end
		end
	end
	local function addField(name, label, zone, order)
		local b = round(make("TextButton", grid, { Text = "", LayoutOrder = order }), 12)
		local paint = hoverable(b, function() return cfg.field == name and PICKED or 0.96 end)
		tiles[name] = {
			paint = paint, zone = zone, edge = outline(b, C.accent, 0, 1.5),
			note = make("TextLabel", b, { TextSize = 13, TextColor3 = C.soft, Position = UDim2.fromOffset(14, 27), Size = UDim2.new(1, -24, 0, 16) }),
		}
		make("TextLabel", b, { Text = label, FontFace = MEDIUM, Position = UDim2.fromOffset(14, 8), Size = UDim2.new(1, -24, 0, 18) })

		b.MouseButton1Click:Connect(function()
			if name ~= "" then S.skips[name] = nil end
			cfg.field, S.replan = name, true
			save()
			refreshFields()
		end)
	end
	addField("", "Automatic", nil, 0)
	for i, z in fields() do addField(z.Name, z.Name, z, i) end

	-- Rows used by the Auto and Settings pages
	local settingRefresh = {}
	local function setting(parent, order, label, note)
		local b = round(make("TextButton", parent, { Text = "", Size = UDim2.new(1, 0, 0, 50), LayoutOrder = order }), 12)
		hoverable(b)
		make("TextLabel", b, { Text = label, FontFace = MEDIUM, Position = UDim2.fromOffset(12, 7), Size = UDim2.new(1, -120, 0, 18) })
		local hint = make("TextLabel", b, { Text = note, TextSize = 14, TextColor3 = C.soft, Position = UDim2.fromOffset(12, 26), Size = UDim2.new(1, -120, 0, 17) })
		return b, hint
	end
	local function toggle(parent, order, key, label, note)
		local b = setting(parent, order, label, note)
		local set = switch(b)
		local function refresh() set(cfg[key]) end
		table.insert(settingRefresh, refresh)
		b.MouseButton1Click:Connect(function()
			cfg[key] = not cfg[key]
			if BEHAVIOUR[key] ~= nil then S.replan = true end
			save()
			refresh()
		end)
	end
	local function choice(parent, order, label, note, text, click)
		local b = setting(parent, order, label, note)
		local tag = box(b, C.raised, 15, { Size = UDim2.fromOffset(92, 30), AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0) })
		local value = make("TextLabel", tag, { FontFace = MEDIUM, TextSize = 14, Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center })
		local function refresh() value.Text = text() end
		table.insert(settingRefresh, refresh)
		b.MouseButton1Click:Connect(function() click() save() refresh() end)
	end

	local function entry(parent, hint) -- a text box with a button
		local row = make("Frame", parent, { Size = UDim2.new(1, 0, 0, 54), LayoutOrder = 1 })
		local input = round(make("TextBox", row, {
			Text = "", PlaceholderText = hint, PlaceholderColor3 = C.faint, FontFace = BODY, TextSize = 15, TextColor3 = C.ink,
			TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, BackgroundColor3 = C.field, ClipsDescendants = true,
			Position = UDim2.fromOffset(12, 10), Size = UDim2.new(1, -112, 0, 34),
		}), 10)
		outline(input)
		make("UIPadding", input, { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12) })
		return input, round(make("TextButton", row, {
			Text = "Save", FontFace = SEMI, BackgroundColor3 = C.raised, BackgroundTransparency = 0,
			Position = UDim2.new(1, -92, 0, 10), Size = UDim2.fromOffset(80, 34),
		}), 17)
	end

	-- Auto page: every switch, all off to begin with
	local questSet = group(pages.Auto, 1, "Quests and fields", true, function()
		return count({}, { "farm", "tokens", "turnIn", "acceptNew", "dispensers", "chase", "lookAhead", "stickers" })
	end)
	toggle(questSet, 1, "farm", "Collect pollen", "Walks to the field your quests need.")
	toggle(questSet, 2, "tokens", "Grab tokens", "Picks up tokens while in a field.")
	toggle(questSet, 3, "turnIn", "Turn in quests", "Walks to the bear when one is done.")
	toggle(questSet, 4, "acceptNew", "Take the next quest", "Talks to the bear again after turning in.")
	toggle(questSet, 5, "dispensers", "Free pickups", "Dispensers and clocks that cost nothing.")
	toggle(questSet, 6, "chase", "Go after quest items", "Pops blooms, does quests that pay them.")
	toggle(questSet, 7, "lookAhead", "Save for later quests", "Keeps items your next quests need.")
	toggle(questSet, 8, "stickers", "Find hidden stickers", "Walks to the ones on the map.")
	choice(questSet, 9, "Quest order", "Help the most at once, or finish one", function() return cfg.mode == "most" and "Most" or "One by one" end,
		function() cfg.mode = cfg.mode == "most" and "one" or "most" S.replan = true end)
	choice(questSet, 10, "Go home at", "How full the bag gets first.", function() return cfg.bag .. "%" end,
		function() cfg.bag = cfg.bag <= 50 and 100 or cfg.bag - 25 end)

	local mobSet, mobRows = group(pages.Auto, 3, "Auto kill", false, function() return count(cfg.mobs) end), {}
	local function clock(s) return ("%d:%02d"):format(s // 60, s % 60) end
	local function mobState(kind)
		local ready, soonest, why, weak = 0, nil, nil, nil
		for _, sp in workspace.MonsterSpawners:GetChildren() do
			local k = sp:FindFirstChild("MonsterType")
			if k and k.Value == kind then
				local left = respawnIn(sp)
				local reason = skipped("mob " .. sp.Name)
				local ours, theirs = matchUp(groupOf(sp))
				if ours < theirs then
					if not weak or theirs - ours < weak[2] - weak[1] then weak = { ours, theirs } end
				elseif reason then why = reason
				elseif left <= 0 then ready += 1
				elseif not soonest or left < soonest then soonest = left end
			end
		end
		return ready > 0 and ready .. " ready" or soonest and "Back in " .. clock(math.ceil(soonest)) or why or weak and ("Too strong, you %d vs %d"):format(weak[1], weak[2]) or "None here"
	end
	for i, m in ipairs(MOBS) do
		local kind = m[1]
		local b, note = setting(mobSet, i, m[2], m[3])
		mobRows[kind] = { set = switch(b), note = note, about = m[3] }
		b.MouseButton1Click:Connect(function()
			cfg.mobs[kind] = not cfg.mobs[kind] and true or nil
			for _, sp in workspace.MonsterSpawners:GetChildren() do S.skips["mob " .. sp.Name] = nil end
			S.replan = true
			save()
			refreshAuto()
		end)
	end
	choice(mobSet, #MOBS + 1, "Run away at", "Health left when it goes to rest.", function() return cfg.retreat .. "%" end,
		function() cfg.retreat = cfg.retreat >= 70 and 30 or cfg.retreat + 10 end)

	local itemSet, itemRows = group(pages.Auto, 5, "Use items", false, function() return count(cfg.items, { "questItems", "feed", "jelly" }) end), {}
	choice(itemSet, 1, "Use each one every", "Longer if the item has its own cooldown.", function() return cfg.itemEvery < 60 and cfg.itemEvery .. " sec" or cfg.itemEvery // 60 .. " min" end,
		function() cfg.itemEvery = ({ [30] = 60, [60] = 120, [120] = 300, [300] = 600 })[cfg.itemEvery] or 30 end)
	choice(itemSet, 2, "Always keep", "Never uses the last few of anything.", function() return tostring(cfg.itemKeep) end,
		function() cfg.itemKeep = ({ [0] = 1, [1] = 5, [5] = 10, [10] = 25 })[cfg.itemKeep] or 0 end)
	toggle(itemSet, 3, "questItems", "Use items for quests", "When a quest asks, uses just enough.")
	local function addItem(name, order, when)
		local def = EggTypes.Get(name)
		if not def then return end
		local b, note = setting(itemSet, order, def.DisplayName or name, "")
		itemRows[name] = { button = b, set = switch(b), note = note, when = when }
		b.MouseButton1Click:Connect(function()
			cfg.items[name] = not cfg.items[name] and true or nil
			save()
			refreshAuto()
		end)
	end
	for i, name in ipairs(FIELD_ITEMS) do addItem(name, 10 + i, "used in fields") end
	for i, name in ipairs(BAG_ITEMS) do addItem(name, 50 + i, "used when the bag is full") end
	toggle(itemSet, 4, "jelly", "Royal Jelly on basic bees", "Turns them into better ones, never gifted ones.")
	toggle(itemSet, 90, "feed", "Feed treats", "Gives plain treats to your weakest bee.")

	function refreshAuto()
		for kind, row in pairs(mobRows) do
			row.set(cfg.mobs[kind] == true)
			row.note.Text = mobState(kind) .. ". " .. row.about .. "."
		end
		for name, row in pairs(itemRows) do
			local n = itemCount(name)
			row.button.Visible = n > 0 or cfg.items[name] == true -- only what you own
			row.note.Text = n .. " left, " .. row.when
			row.set(cfg.items[name] == true)
		end
	end
	table.insert(settingRefresh, function() refreshAuto() end)

	local shopSet = group(pages.Auto, 7, "Shopping and eggs", false, function()
		return count({}, { "buyGear", "buyEggs", "hatch", "hatchSpecial" })
	end)
	toggle(shopSet, 1, "buyGear", "Buy better gear", "Speed, bags, tools, glider and hive slots.")
	toggle(shopSet, 2, "buyEggs", "Buy eggs", "Basic eggs while the hive has room.")
	toggle(shopSet, 3, "hatch", "Hatch basic eggs", "Puts them in empty slots.")
	toggle(shopSet, 4, "hatchSpecial", "Hatch special eggs", "Silver, gold and diamond, in empty slots.")

	-- Configurations: named copies of everything in Auto plus the field choice
	local CONFIG_FILE = "autoquest_configs.json"
	local configs = {}
	pcall(function()
		if isfile(CONFIG_FILE) then configs = Http:JSONDecode(readfile(CONFIG_FILE)) end
	end)
	S.configs = configs
	local function saveConfigs() pcall(function() writefile(CONFIG_FILE, Http:JSONEncode(configs)) end) end
	local applyLook
	local function useConfig(values, name)
		for k, default in pairs(BEHAVIOUR) do
			local v = values[k]
			cfg[k] = copy(type(v) == type(default) and v or default)
		end
		cfg.showPath = values.showPath == true
		cfg.config, S.replan = name, true
		save()
		applyLook()
	end

	local configSet, configRows = group(pages.Settings, 1, "Configurations", true, function() return cfg.config end), {}
	local nameBox, saveBtn = entry(configSet, "Name this setup")
	local function refreshConfigs()
		for _, row in pairs(configRows) do row:Destroy() end
		table.clear(configRows)
		local names = {}
		for name in pairs(configs) do table.insert(names, name) end
		table.sort(names)
		for i, name in ipairs(names) do
			local b = setting(configSet, i + 1, name, cfg.config == name and "Loaded last" or "Click to load")
			local del = round(make("TextButton", b, {
				Text = "Delete", FontFace = MEDIUM, TextSize = 14, BackgroundColor3 = C.raised, BackgroundTransparency = 0,
				AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(92, 30),
			}), 15)
			b.MouseButton1Click:Connect(function() useConfig(configs[name], name) end)
			del.MouseButton1Click:Connect(function()
				if del.Text == "Delete" then
					del.Text = "Sure?"
					task.delay(3, function() if del.Parent then del.Text = "Delete" end end)
					return
				end
				configs[name] = nil
				if cfg.config == name then cfg.config = "" end
				save()
				saveConfigs()
				refreshConfigs()
			end)
			configRows[name] = b
		end
	end
	table.insert(settingRefresh, refreshConfigs)
	local function saveConfig()
		local name = nameBox.Text:gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 24)
		if name == "" then name = cfg.config end -- empty box: update the one in use
		if name == "" then nameBox.PlaceholderText = "Type a name first" return end
		local values = { showPath = cfg.showPath }
		for k in pairs(BEHAVIOUR) do values[k] = copy(cfg[k]) end
		configs[name], cfg.config, nameBox.Text = values, name, ""
		save()
		saveConfigs()
		refreshConfigs()
	end
	saveBtn.MouseButton1Click:Connect(saveConfig)
	choice(configSet, 100, "Everything off", "Turns off every switch in Auto.", function() return "Turn off" end, function() useConfig({}, "") end)

	-- Discord. The saved link is never shown again, only its last four characters.
	local hookSet = group(pages.Settings, 7, "Discord", false, function()
		return cfg.hook == "" and "Not set up" or D.state ~= "" and "Problem" or "Connected"
	end)
	local hookBox, hookBtn = entry(hookSet, "")
	local hookTest, hookNote = setting(hookSet, 2, "Send a test message", "")
	local function refreshHook(note)
		local set = cfg.hook ~= ""
		hookBox.PlaceholderText = set and "Saved, ends in " .. cfg.hook:sub(-4) or "Paste your webhook link"
		hookBtn.Text = hookBox.Text == "" and set and "Remove" or "Save"
		hookNote.Text = note or D.state ~= "" and D.state or set and "Posts one message to your channel." or "Save a link first."
	end
	hookBox:GetPropertyChangedSignal("Text"):Connect(function() refreshHook() end)
	hookBtn.MouseButton1Click:Connect(function()
		local url = hookBox.Text:gsub("%s", "")
		if url ~= "" and not D.valid(url) then refreshHook("That is not a Discord webhook link.") return end
		cfg.hook, D.state, hookBox.Text = url, "", ""
		table.clear(D.queue)
		save()
		refreshHook(url ~= "" and "Saved. Press here to try it." or "Removed.")
	end)
	hookTest.MouseButton1Click:Connect(function()
		if cfg.hook == "" then return end
		refreshHook("Sending...")
		task.spawn(function() -- web requests can't wait inside a click
			local ok, why = D.post("It works", "Auto Quest can post here now.")
			D.state = ok and "" or why
			refreshHook(ok and "Sent, check your channel." or why .. ".")
		end)
	end)
	table.insert(settingRefresh, function() refreshHook() end)
	toggle(hookSet, 3, "noteQuests", "Quests", "When one is turned in.")
	toggle(hookSet, 4, "noteBuys", "Gear and eggs", "When it buys or hatches something.")
	toggle(hookSet, 5, "noteTrouble", "Problems", "Errors and disconnects.")
	choice(hookSet, 6, "Summary", "Honey, quests and more, every so often.", function()
		return cfg.report == 0 and "Off" or cfg.report < 60 and cfg.report .. " min" or cfg.report // 60 .. " hour" .. (cfg.report > 60 and "s" or "")
	end, function() cfg.report = ({ [0] = 15, [15] = 30, [30] = 60, [60] = 180 })[cfg.report] or 0 end)

	local otherSet = group(pages.Settings, 11, "Other", false)
	toggle(otherSet, 1, "showPath", "Show path", "Draws a line along the route.")
	choice(otherSet, 2, "Try skipped things again", "Clears stuck fields, quests and mobs.", function() return "Reset" end, function() table.clear(S.skips) end)
	-- Look
	local function place()
		moveTo(win, tonumber(cfg.pos.x) or 14, tonumber(cfg.pos.y) or -14)
		placePill()
	end
	gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(place)
	function applyLook()
		C.accent = Color3.fromHex(cfg.accent)
		winScale.Scale, pillScale.Scale = scale * cfg.size / 100, scale * cfg.size / 100
		for _, g in ipairs(glass) do g.BackgroundTransparency = cfg.glass / 100 end
		runBtn.BackgroundColor3, bagBar.BackgroundColor3, pillBar.BackgroundColor3 = C.accent, C.accent, C.accent
		for _, seg in ipairs(segments) do seg.Color = Color3.fromHex(cfg.lineColor) end
		for _, f in ipairs(settingRefresh) do f() end
		refreshQuests()
		refreshFields()
		showTab(current)
		place()
	end

	local SWATCHES = { "F5F5F5", "7AB0FF", "5EE0C1", "4ADE80", "C8F04B", "F5B731", "FB9A5B", "FF8FB3", "B69CFF" }
	local function colors(parent, order, key, label)
		local row = make("Frame", parent, { Size = UDim2.new(1, 0, 0, 78), LayoutOrder = order })
		make("TextLabel", row, { Text = label, FontFace = MEDIUM, Position = UDim2.fromOffset(12, 10), Size = UDim2.new(1, -24, 0, 18) })
		local rings = {}
		for i, hex in ipairs(SWATCHES) do
			local b = round(make("TextButton", row, {
				Text = "", Size = UDim2.fromOffset(26, 26), Position = UDim2.fromOffset(14 + (i - 1) * 38, 38),
				BackgroundColor3 = Color3.fromHex(hex), BackgroundTransparency = 0,
			}), 13)
			-- Picked colour: a dark gap and a ring around the dot
			rings[hex] = round(make("Frame", row, { Size = UDim2.fromOffset(32, 32), Position = UDim2.fromOffset(11 + (i - 1) * 38, 35) }), 16)
			outline(rings[hex], C.ink, 0, 2)
			b.MouseButton1Click:Connect(function() cfg[key] = hex save() applyLook() end)
		end
		table.insert(settingRefresh, function() for hex, ring in pairs(rings) do ring.Visible = cfg[key] == hex end end)
	end
	local function cycleThrough(key, list)
		local at = table.find(list, cfg[key]) or 0
		cfg[key] = list[at % #list + 1]
		applyLook()
	end

	local lookSet = group(pages.Settings, 3, "Look", false)
	colors(lookSet, 1, "accent", "Menu color")
	colors(lookSet, 2, "lineColor", "Path color")
	choice(lookSet, 3, "Path width", "How thick the line on the ground is.", function() return ({ [20] = "Thin", [45] = "Normal", [90] = "Thick" })[cfg.lineWidth] or "Custom" end,
		function() cycleThrough("lineWidth", { 20, 45, 90 }) end)
	choice(lookSet, 4, "Menu size", "Makes the whole window bigger or smaller.", function() return cfg.size .. "%" end,
		function() cycleThrough("size", { 70, 80, 90, 100, 110, 120 }) end)
	choice(lookSet, 5, "See-through", "Lets the game show behind the menu.", function() return cfg.glass == 0 and "Off" or cfg.glass .. "%" end,
		function() cycleThrough("glass", { 0, 15, 30, 45, 60 }) end)
	choice(lookSet, 6, "Default look", "Puts colors, size and position back.", function() return "Reset" end, function()
		cfg.accent, cfg.lineColor, cfg.lineWidth, cfg.size, cfg.glass, cfg.pos, cfg.pill = "F5F5F5", "F5B731", 45, 100, 0, {}, {}
		applyLook()
	end)

	-- Keybinds
	local ACTIONS = {
		toggle = function() if S.running then stop() else start() end end,
		menu = function() setShown(not win.Visible) end,
		home = function() S.goHome, S.replan = true, true end,
		skip = function()
			local name = S.plan.field
			if not name or not S.running then return end
			if cfg.field == name then cfg.field = "" save() end
			skip(name, "skipped by you", 600)
			S.replan = true
		end,
		path = function() cfg.showPath = not cfg.showPath save() for _, f in ipairs(settingRefresh) do f() end end,
	}
	S.actions = ACTIONS
	-- Keys the game itself needs
	local TAKEN = { W = true, A = true, S = true, D = true, E = true, Space = true, Up = true, Down = true, Left = true, Right = true, Slash = true }
	local binding, boundAt = nil, 0
	local function keyName(k) return k == "" and "Not set" or (k:gsub("(%l)(%u)", "%1 %2")) end
	local keySet = group(pages.Settings, 5, "Keybinds", false)
	local function keybind(order, id, label, note)
		local b = setting(keySet, order, label, note)
		local tag = box(b, C.raised, 15, { Size = UDim2.fromOffset(104, 30), AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0) })
		local value = make("TextLabel", tag, { FontFace = MEDIUM, TextSize = 14, Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center })
		table.insert(settingRefresh, function()
			local on = binding == id
			value.Text = on and "Press a key" or keyName(cfg.keys[id])
			value.TextColor3 = on and C.onAccent or cfg.keys[id] == "" and C.faint or C.ink
			tag.BackgroundColor3 = on and C.accent or C.raised
		end)
		b.MouseButton1Click:Connect(function()
			binding = binding ~= id and id or nil
			for _, f in ipairs(settingRefresh) do f() end
		end)
	end
	keybind(1, "toggle", "Start or stop", "Same as the button at the top.")
	keybind(2, "menu", "Show or hide menu", "Shrinks it to a small bar.")
	keybind(3, "home", "Make honey now", "Goes to the hive before the bag is full.")
	keybind(4, "skip", "Skip this field", "Leaves it alone for 10 minutes.")
	keybind(5, "path", "Show or hide path", "Turns the line on and off.")
	local bindHelp = make("TextLabel", keySet, { TextSize = 14, TextColor3 = C.faint, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 13 })
	make("UIPadding", bindHelp, { PaddingLeft = UDim.new(0, 12) })
	local HELP = "Click one, then press a key. Backspace clears it, Escape cancels."
	table.insert(settingRefresh, function()
		bindHelp.Text = HELP
		keyHint.Text = keyName(cfg.keys.toggle) .. " starts and stops. " .. keyName(cfg.keys.menu) .. " hides this window."
	end)

	local function finishBinding(key)
		local id = binding
		if key ~= "Escape" then
			if TAKEN[key] then bindHelp.Text = keyName(key) .. " is used by the game, pick another." return end
			if key == "Backspace" then key = "" end
			for other, k in pairs(cfg.keys) do if key ~= "" and k == key and other ~= id then cfg.keys[other] = "" end end
			cfg.keys[id] = key
			save()
		end
		binding, boundAt = nil, os.clock()
		for _, f in ipairs(settingRefresh) do f() end
	end

	table.insert(conns, UIS.InputBegan:Connect(function(input, typing)
		if input.UserInputType ~= Enum.UserInputType.Keyboard then return end
		local key = input.KeyCode.Name
		if binding then
			if not UIS:GetFocusedTextBox() then finishBinding(key) end
			return
		end
		if typing or os.clock() - boundAt < 0.2 then return end
		for id, k in pairs(cfg.keys) do
			if k == key and ACTIONS[id] then ACTIONS[id]() return end
		end
	end))

	-- Always on while the script is loaded: Roblox fires Idled after a couple of quiet minutes and kicks at 20.
	-- A right click counts as being here. It needs more rights than the game modules allow, so raise them just for that.
	table.insert(conns, lp.Idled:Connect(function()
		if setthreadidentity then setthreadidentity(8) end
		local ok, err = pcall(function()
			local user = game:GetService("VirtualUser")
			user:CaptureController()
			user:ClickButton2(Vector2.zero)
		end)
		if setthreadidentity then setthreadidentity(2) end
		if ok then S.afk = (S.afk or 0) + 1 else S.uiError = "anti-AFK: " .. tostring(err) end
	end))

	-- Needs more rights than the rest, and is only a nice extra, so it may never stop the script from starting
	if setthreadidentity then setthreadidentity(8) end
	pcall(function()
		table.insert(conns, game:GetService("GuiService").ErrorMessageChanged:Connect(function(message)
			if cfg.hook ~= "" and cfg.noteTrouble and message ~= "" then task.spawn(D.post, "Disconnected", message) end
		end))
		D.watching = true
	end)
	if setthreadidentity then setthreadidentity(2) end

	local lastHoney = lp.CoreStats.Honey.Value
	table.insert(conns, lp.CoreStats.Honey.Changed:Connect(function(v)
		if S.running and v > lastHoney then S.honey += v - lastHoney end
		lastHoney = v
	end))

	local function refreshStatus()
		nowDot.BackgroundColor3 = S.running and C.good or C.edge
		pillDot.BackgroundColor3 = nowDot.BackgroundColor3
		runBtn.Text = S.running and "Stop" or "Start"
		statusText.Text = S.status:sub(1, 1):upper() .. S.status:sub(2)
		bagText.Text = short(pollen()) .. " / " .. short(capacity())
		pillText.Text = statusText.Text
		local list = working()
		refreshWork(list)
		pillNote.Text = #list > 0 and "For " .. list[1].quest.title .. (#list > 1 and " +" .. #list - 1 or "")
			or S.running and short(S.honey) .. " honey made" or "Click to open"
		bagBar.Size = UDim2.fromScale(math.clamp(pollen() / math.max(1, capacity()), 0, 1), 1)
		pillBar.Size = bagBar.Size
		for _, stat in ipairs(BIG) do stat.label.Text = stat[2]() end
		local any = false
		for _, stat in ipairs(STATS) do
			local v = stat[2]()
			stat.row.Visible, stat.label.Text = v ~= 0, tostring(v)
			any = any or v ~= 0
		end
		statCard.Visible = any
		for _, f in ipairs(summaries) do f() end
	end

	applyLook()

	task.spawn(function()
		local n = 0
		while S.alive and gui.Parent do
			local dt = task.wait(0.5)
			if S.running then S.active += dt end
			local ok, err = pcall(function()
				if n % 4 == 0 then S.quests = readQuests() end
				refreshStatus()
				if current == "Quests" then refreshQuests() refreshSoon() elseif current == "Fields" then refreshFields() elseif current == "Auto" and n % 2 == 0 then refreshAuto() end
			end)
			if not ok then S.uiError = tostring(err) end
			n += 1
		end
		S.running = false
		line:Destroy()
		for _, c in ipairs(conns) do c:Disconnect() end
	end)
end

buildMenu()
start()
