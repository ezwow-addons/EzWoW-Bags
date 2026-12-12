local addon, ns = ...
_G.EzWoW_Bags = ns
ns.name = addon
ns.defaults = {
    replace = true, columns = 12, sectionColumns = 2, size = 30,
    scale = 1, opacity = .96, view = "sections",
    itemLevel = true, labels = true, emptySlots = false, newSection = false,
    itemSort = "name", sectionSort = "name", growUp = false,
    language = "auto", categories = {}, custom = {}, assignments = {},
    autoSellJunk = true, autoRepair = true, moneyLog = true, tradeWhisper = true,
    -- Auction house helpers
    ahSell = true, ahUndercutMode = "copper", ahUndercutCopper = 1, ahUndercutPercent = 1,
    ahBuyPanel = true, ahPriceTab = true, historyDays = 60, tooltipTrend = true,
    itemLock = true,
}
ns.state = { bank = false, auction = false, merchant = false, mail = false, trade = false }
ns.newItems, ns.seen = {}, {}

function ns.Copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = ns.Copy(v) end
    return out
end

-- EzWoW-Tooltip's saved item options for this character (its per-character profile when used).
function ns.TooltipMerchantSettings()
    local global = type(EzWoW_TooltipDB) == "table" and EzWoW_TooltipDB or nil
    if not global then return nil end
    local item = type(global.item) == "table" and global.item or {}
    local perChar = type(EzWoW_TooltipPerCharDB) == "table" and EzWoW_TooltipPerCharDB or nil
    if perChar and type(global.general) == "table" and global.general.SavedVariablesPerCharacter
        and type(perChar.item) == "table" then
        local merged = {}
        for k, v in pairs(item) do merged[k] = v end
        for k, v in pairs(perChar.item) do merged[k] = v end
        return merged
    end
    return item
end

function ns.InitDB()
    local db = type(EzWoW_BagsDB) == "table" and EzWoW_BagsDB or {}
    db.settings = type(db.settings) == "table" and db.settings or {}
    for k, v in pairs(ns.defaults) do
        if type(db.settings[k]) ~= type(v) then db.settings[k] = ns.Copy(v) end
    end
    for _, key in ipairs({ "characters", "markets", "history", "locks", "auctionCart" }) do
        if type(db[key]) ~= "table" then db[key] = {} end
    end
    local s = db.settings
    local function clamp(k, lo, hi)
        local n = tonumber(s[k])
        if not n or n ~= n then n = ns.defaults[k] end
        s[k] = math.max(lo, math.min(hi, n))
    end
    clamp("columns", 6, 20); clamp("sectionColumns", 1, 3); clamp("size", 28, 56)
    clamp("scale", .65, 1.4); clamp("opacity", .4, 1)
    s.columns, s.sectionColumns, s.size = math.floor(s.columns), math.floor(s.sectionColumns), math.floor(s.size)
    -- Keep a height chosen before the resize setting was renamed.
    if s.windowHeight == nil then s.windowHeight = s.maxHeight end
    s.maxHeight = nil
    -- window height set with the resize grip; nil: the height follows the contents
    if s.windowHeight ~= nil then
        local n = tonumber(s.windowHeight)
        s.windowHeight = n and n == n and math.floor(math.max(399, math.min(1400, n))) or nil
    end
    clamp("ahUndercutCopper", 0, 10000000); clamp("ahUndercutPercent", 0, 50); clamp("historyDays", 30, 120)
    s.ahUndercutCopper, s.historyDays = math.floor(s.ahUndercutCopper), math.floor(s.historyDays)
    if s.ahUndercutMode ~= "copper" and s.ahUndercutMode ~= "percent" then s.ahUndercutMode = "copper" end
    if s.view ~= "sections" and s.view ~= "grid" and s.view ~= "list" then s.view = "sections" end
    if (db.version or 1) < 2 and ns.API.ModernBank() then
        for _, char in pairs(db.characters) do
            if char.bank then char.legacyBank, char.bank = char.bank, nil end
        end
    end
    db.version = 2
    -- One time: auto-sell and auto-repair used to be EzWoW-Tooltip options. Keep a choice made there.
    if not db.merchantMigrated then
        db.merchantMigrated = true
        local old = ns.TooltipMerchantSettings()
        for _, key in ipairs({ "autoSellJunk", "autoRepair" }) do
            if old and type(old[key]) == "boolean" then s[key] = old[key] end
        end
    end
    EzWoW_BagsDB, ns.db, ns.cfg = db, db, s
    local guid = UnitGUID and UnitGUID("player")
    ns.realm = ns.ResolveRealm(db, guid)
    local first = UnitName("player")
    local name = ns.API.PlayerName()
    ns.player = name .. " - " .. ns.realm
    local oldKey = first .. " - " .. ns.realm
    -- Keep the old bank snapshot when upgrading from first-name-only keys.
    local old = db.characters[oldKey]
    if oldKey ~= ns.player and old and not db.characters[ns.player] and (not old.guid or old.guid == guid) then
        db.characters[ns.player], db.characters[oldKey] = old, nil
    end
    if guid then
        for key, char in pairs(db.characters) do
            if key ~= ns.player and char.guid == guid and not db.characters[ns.player] then
                db.characters[ns.player], db.characters[key] = char, nil
                break
            end
        end
    end
    ns.market = ns.realm .. ":" .. (UnitFactionGroup("player") or "Unknown")
    ns.MergeEmptyRealm(db, name)
    ns.selected, ns.storage = ns.player, "bags"
    ns.baselineUntil = GetTime() + 5
end

-- The server's name. GetRealmName() has come back empty on this server since the
-- evening of 2026-11-21: the prices then went to a new ":Horde" market (the older
-- prices and graphs no longer showed), this character got a new key, and the other
-- characters dropped out of the lists. The name last seen for this server (the
-- number in the player GUID), or the one on a character record of this server, is
-- used then.
local function plainText(value)
    if type(value) ~= "string" or (type(issecretvalue) == "function" and issecretvalue(value)) then return nil end
    if value == "" then return nil end
    return value
end
local function serverOf(guid)
    if type(guid) ~= "string" or (type(issecretvalue) == "function" and issecretvalue(guid)) then return nil end
    return guid:match("^Player%-(%d+)%-")
end
function ns.ResolveRealm(db, guid)
    local id = serverOf(guid)
    local name = plainText(GetRealmName and GetRealmName())
    if name then
        if id then
            db.realmNames = type(db.realmNames) == "table" and db.realmNames or {}
            db.realmNames[id] = name
        end
        return name
    end
    if id and type(db.realmNames) == "table" and plainText(db.realmNames[id]) then return db.realmNames[id] end
    local fromServer
    for _, char in pairs(type(db.characters) == "table" and db.characters or {}) do
        if type(char) == "table" and plainText(char.realm) then
            if guid and char.guid == guid then return char.realm end
            if id and serverOf(char.guid) == id then fromServer = fromServer or char.realm end
        end
    end
    if fromServer then return fromServer end
    return plainText(GetNormalizedRealmName and GetNormalizedRealmName()) or ""
end

-- Data written while the server's name was empty (this character's "Name - " key and
-- the ":Faction" market) goes back under the server's name once it is known: the
-- newer price of each item, the price records of both, this character's locks.
function ns.MergeEmptyRealm(db, name)
    if ns.realm == "" then return end
    local own = type(db.characters) == "table" and db.characters[ns.player]
    if type(own) == "table" and not plainText(own.realm) then own.realm = ns.realm end
    local faction = UnitFactionGroup("player") or "Unknown"
    local emptyMarket, market = ":" .. faction, ns.market
    if ns.AuctionCart and type(db.auctionCart) == "table" then ns.AuctionCart.MergeMarket(db.auctionCart, emptyMarket, market) end
    if type(db.markets) == "table" and type(db.markets[emptyMarket]) == "table" then
        local from = db.markets[emptyMarket]
        local to = type(db.markets[market]) == "table" and db.markets[market] or {}
        to.items = type(to.items) == "table" and to.items or {}
        for id, price in pairs(type(from.items) == "table" and from.items or {}) do
            local old = to.items[id]
            if type(price) == "table" and (type(old) ~= "table" or (tonumber(price.time) or 0) >= (tonumber(old.time) or 0)) then
                to.items[id] = price
            end
        end
        for _, key in ipairs({ "updatedTime", "fullScan", "requested" }) do
            local a, b = tonumber(from[key]), tonumber(to[key])
            if a and (not b or a > b) then to[key] = a end
        end
        if (tonumber(from.replicaTime) or 0) > (tonumber(to.replicaTime) or 0) then
            to.replicaTime, to.replicaCount = from.replicaTime, from.replicaCount
        end
        db.markets[market], db.markets[emptyMarket] = to, nil
    end
    if type(db.history) == "table" and type(db.history[emptyMarket]) == "table" then
        local to = type(db.history[market]) == "table" and db.history[market] or {}
        for id, records in pairs(db.history[emptyMarket]) do
            to[id] = ns.History.MergeRecords(to[id], records)
        end
        db.history[market], db.history[emptyMarket] = to, nil
    end
    -- the shared prices remember which market took them: the empty one is this one
    local scopes = type(EzWoW_TooltipDB) == "table" and EzWoW_TooltipDB.EzWoWBagsPriceScopes
    if type(scopes) == "table" then
        for _, scope in pairs(scopes) do
            if type(scope) == "table" and scope.market == emptyMarket then scope.market = market end
        end
    end
    local emptyKey = tostring(name) .. " - "
    if emptyKey ~= ns.player and type(db.locks) == "table" and type(db.locks[emptyKey]) == "table" then
        local to = type(db.locks[ns.player]) == "table" and db.locks[ns.player] or {}
        for id, value in pairs(db.locks[emptyKey]) do to[id] = value end
        db.locks[ns.player], db.locks[emptyKey] = to, nil
    end
end

function ns.Print(message)
    if DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage("|cff72dbbeEzWoW Bags|r " .. tostring(message)) end
end

function ns.Money(value)
    value = math.floor(value or 0)
    local gold, silver, copper = math.floor(value / 10000), math.floor(value / 100) % 100, value % 100
    local function coin(number, kind)
        return number .. "|TInterface\\MoneyFrame\\UI-" .. kind .. "Icon:12:12:2:0|t"
    end
    return (gold > 0 and (coin(gold, "Gold") .. "  ") or "") .. coin(silver, "Silver") .. "  " .. coin(copper, "Copper")
end

-- Two coin units at most (gold+silver, silver+copper or copper), zero parts left out.
function ns.MoneyShort(value, size)
    value = math.floor(math.max(0, tonumber(value) or 0) + .5)
    size = size or 11
    local gold, silver, copper = math.floor(value / 10000), math.floor(value / 100) % 100, value % 100
    local function coin(number, kind)
        return number .. "|TInterface\\MoneyFrame\\UI-" .. kind .. "Icon:" .. size .. ":" .. size .. ":1:0|t"
    end
    local parts = {}
    if gold > 0 then
        parts[1] = coin(gold, "Gold")
        if silver > 0 then parts[2] = coin(silver, "Silver") end
    elseif silver > 0 then
        parts[1] = coin(silver, "Silver")
        if copper > 0 then parts[2] = coin(copper, "Copper") end
    else parts[1] = coin(copper, "Copper") end
    return table.concat(parts, " ")
end

-- bagChange: redrawn because the bags changed (not by a click in the window); while the mouse is over
-- the window the icons then keep their places (UI/Window.lua, renderHold)
function ns.Refresh(bagChange)
    if ns.rendering then ns.viewDirty = true; return end
    if ns.window and ns.window:IsShown() then
        ns.rendering = true
        local ok, err = pcall(ns.Render, bagChange)
        ns.rendering = false
        if not ok then error(err) end
    end
end

function ns.Dirty()
    ns.dirty = true
end
