local _, ns = ...
local Catalog = {}; ns.PriceCatalog = Catalog
-- Use item class IDs, never the positional indexes of legacy auction menus.
local classes = { {2,"무기","Weapon","equipment"}, {4,"방어구","Armor","equipment"},
    {1,"가방","Container","bags"}, {0,"소모품","Consumable","consumable"},
    {7,"직업용품","Trade Goods","materials"}, {9,"제조법","Recipe","recipe"},
    {6,"투사체","Projectile","other"}, {11,"화살통","Quiver","bags"},
    {3,"보석","Gem","materials"}, {12,"퀘스트","Quest","quest"}, {15,"기타","Miscellaneous","other"} }
function Catalog.Categories()
    local out = { {name = ns.T("show") .. " · " .. ns.T("grid"), icon = "prices"} }
    local classInfo = (C_Item and C_Item.GetItemClassInfo) or GetItemClassInfo
    local subInfo = (C_Item and C_Item.GetItemSubClassInfo) or GetItemSubClassInfo
    local subs = (C_AuctionHouse and C_AuctionHouse.GetAuctionItemSubClasses) or GetAuctionItemSubClasses
    local ko = ns.cfg.language == "koKR" or (ns.cfg.language == "auto" and GetLocale() == "koKR")
    for _, row in ipairs(classes) do
        local id = row[1]
        out[#out + 1] = {class = id, name = classInfo and classInfo(id) or row[ko and 2 or 3], icon = row[4]}
        if Catalog.class == id and subInfo then
            local ids = {}
            if subs then
                local ok, values = pcall(function() return {subs(id)} end)
                if ok then ids = type(values[1]) == "table" and values[1] or values end
            else
                for sub = 0, 20 do
                    local ok, label = pcall(subInfo, id, sub)
                    if ok and label and label ~= "" then ids[#ids + 1] = sub end
                end
            end
            for _, sub in ipairs(ids) do
                if type(sub) == "number" then
                    local label = subInfo(id, sub)
                    if label and label ~= "" then out[#out + 1] = {class = id, sub = sub, name = "  " .. label, icon = row[4]} end
                end
            end
        end
    end
    return out
end
function Catalog.Select(class, sub)
    Catalog.class, Catalog.sub = class, sub
    ns.scroll:SetVerticalScroll(0); ns.Refresh()
end
-- Price rows have their own cache. Building the catalog must never rescan physical bags.
local BUDGET, BUDGET_COMBAT = 4, 1.5        -- ms of a frame for a search
-- Item names the client has not loaded: asked for with this many on the way at once (it has most of them and answers
-- at once; the server answers about 20 a second), again when no answer came.
local ON_THE_WAY, ANSWER_WAIT, ASK_TRIES = 40, 8, 2
-- names of priced items found out little by little after login (per second, while nothing is searched)
local FILL_DELAY, FILL_GAP, FILL_ASK, FILL_LOOK = 60, .5, 5, 300
-- The names of priced items are kept (per language): the client loads an item's data only when it is asked for, a
-- few thousand of them took a search a minute and more after every login (2026-12-01, user).
local function nameStore()
    ns.db.names = type(ns.db.names) == "table" and ns.db.names or {}
    local locale = GetLocale and GetLocale() or "?"
    local names = ns.db.names[locale]
    if type(names) ~= "table" then
        names = {}
        ns.db.names[locale] = names
    end
    return names
end
local function remember(id, name)
    if type(name) ~= "string" or name == "" or name == "#" .. id then return end
    local names = nameStore()
    if names[id] ~= name then names[id] = name end
end
local function isLoaded(id)
    local fn = C_Item and C_Item.IsItemDataCachedByID
    if not fn then return true end
    local ok, loaded = pcall(fn, id)
    return not ok or loaded == true
end
local function request(id)
    local fn = C_Item and C_Item.RequestLoadItemDataByID
    if fn then pcall(fn, id) else ns.API.Info(id) end
end
-- an item known by its kept name only (type and class need no loading; level and quality do)
local function lightEntry(id, name)
    local _, itemType, subType, equipLoc, icon, classID, subClassID = ns.API.Instant(id)
    local e = { id = id, count = 1, name = name, type = itemType or "", subType = subType or "", equipLoc = equipLoc,
        icon = icon, classID = classID, subClassID = subClassID, level = 0, quality = 1 }
    ns.SetSearchText(e)
    return e
end
local function plainList(c)
    c.ids = {}
    local market = ns.db.markets[ns.market]
    for id in pairs(market and market.items or {}) do c.ids[#c.ids + 1] = id end
    table.sort(c.ids)
end
-- New prices arrived: the search goes on with the items that came new. (Starting over with every change kept a
-- search from ever getting through while prices were coming in.) false: the list has to be built again.
local function mergePrices(c, revision)
    if not c.predicate then return false end
    local market = ns.db.markets[ns.market]
    local items = market and market.items or {}
    for id in pairs(c.known) do if not items[id] then return false end end
    for id in pairs(items) do
        if not c.known[id] then
            c.known[id] = true; c.total = c.total + 1
            c.ids[#c.ids + 1] = id; c.done = false
        end
    end
    c.revision = revision
    return true
end
function Catalog.Get(query)
    query = query or ""
    local revision = ns.Auction.revision or 0
    local current = Catalog.current
    if current and current.market == ns.market and current.query == query and current.language == ns.cfg.language and current.class == Catalog.class and current.sub == Catalog.sub
        and (current.revision == revision or mergePrices(current, revision)) then return current end
    local c = { market = ns.market, revision = revision, query = query, language = ns.cfg.language, class = Catalog.class, sub = Catalog.sub, ids = {}, rows = {}, cursor = 1,
        waiting = {}, waitingCount = 0, seen = {}, known = {}, ask = {}, askAt = 1, sent = {}, sentCount = 0 }
    Catalog.current = c
    plainList(c)
    c.total = #c.ids
    if query:match("^%s*$") and c.class == nil then
        c.rows, c.done = c.ids, true -- No item-info requests are needed just to list prices.
    else
        for _, id in ipairs(c.ids) do c.known[id] = true end
        c.predicate, c.error = ns.Search.Compile(query)
        c.needsData = query:find("[<>=]") ~= nil -- (item level, quality: not known from the name alone)
        c.done = not c.predicate
        c.startAt = GetTime() + .2 -- Debounce typing before querying item metadata.
    end
    return c
end
local function unsend(c, id)
    if c.sent[id] then c.sent[id] = nil; c.sentCount = c.sentCount - 1 end
end
local function settle(c, id, again)
    if not c.waiting[id] then return end
    unsend(c, id)
    if c.waiting[id] ~= "left" then c.waitingCount = c.waitingCount - 1 end
    c.waiting[id] = nil
    if again then c.ids[#c.ids + 1] = id; c.done = false end
end
function Catalog.MetadataReady(id)
    local market = ns.db and ns.db.markets[ns.market]
    if market and market.items and market.items[id] then remember(id, (ns.API.Info(id))) end
    local c = Catalog.current
    if c and c.predicate then settle(c, id, true) end
end
-- the game has no such item: not waited for any more
function Catalog.MetadataFailed(id)
    local c = Catalog.current
    if c and c.predicate then settle(c, id, false) end
end
-- Items looked through so far, or nil when all are (an item whose name is still loading counts as not yet).
function Catalog.StatusText(c)
    if not c.predicate then return nil end
    local left = math.max(0, #c.ids - c.cursor + 1) + c.waitingCount
    if left <= 0 then return nil end
    return ns.T("search") .. " … " .. math.max(0, c.total - left) .. "/" .. c.total
end
-- Keeps a fixed number of names on the way: the next ones go out as answers come, however fast the server is.
local function pump(c)
    if c.waitingCount <= 0 then return end
    local clock = GetTime()
    if clock >= (c.lookAt or 0) then
        c.lookAt = clock + .5
        for id, at in pairs(c.sent) do
            if clock - at >= ANSWER_WAIT then
                c.sent[id] = nil; c.sentCount = c.sentCount - 1
                if isLoaded(id) then settle(c, id, true)
                elseif c.waiting[id] and c.waiting[id] ~= "left" then
                    if c.waiting[id] >= ASK_TRIES then
                        c.waiting[id] = "left"; c.waitingCount = c.waitingCount - 1 -- (still taken when its name comes)
                    else c.ask[#c.ask + 1] = id end
                end
            end
        end
        if c.waitingCount <= 0 then ns.viewDirty = true end
    end
    while c.sentCount < ON_THE_WAY and c.askAt <= #c.ask do
        local id = c.ask[c.askAt]
        c.askAt = c.askAt + 1
        local tries = c.waiting[id]
        if tries and tries ~= "left" and not c.sent[id] then
            c.waiting[id] = tries + 1
            c.sent[id] = clock; c.sentCount = c.sentCount + 1
            request(id)
        end
    end
end
local function showProgress(c)
    if GetTime() < (c.textAt or 0) then return end
    c.textAt = GetTime() + .1
    local text = Catalog.StatusText(c)
    if text and ns.window.status then ns.window.status:SetText(text) end
end
-- Names of priced items not known yet, a few at a time while nothing is searched (Catalog.Tick).
local fill = { cursor = 0 }
function Catalog.Fill()
    local clock = GetTime()
    fill.startAt = fill.startAt or clock + FILL_DELAY
    if fill.done == ns.market or clock < fill.startAt or clock < (fill.nextAt or 0) then return end
    fill.nextAt = clock + FILL_GAP
    if InCombatLockdown and InCombatLockdown() then return end
    if fill.market ~= ns.market or not fill.ids then
        local market = ns.db.markets[ns.market]
        fill.market, fill.ids, fill.cursor = ns.market, {}, 0
        local names = nameStore()
        for id in pairs(market and market.items or {}) do
            if not names[id] then fill.ids[#fill.ids + 1] = id end
        end
    end
    local names, looked, asked = nameStore(), 0, 0
    while fill.cursor < #fill.ids and looked < FILL_LOOK and asked < FILL_ASK do
        fill.cursor, looked = fill.cursor + 1, looked + 1
        local id = fill.ids[fill.cursor]
        if not names[id] then
            if isLoaded(id) then remember(id, (ns.API.Info(id)))
            else asked = asked + 1; request(id) end
        end
    end
    if fill.cursor >= #fill.ids then fill.done, fill.ids = ns.market, nil end
end
function Catalog.Tick()
    local c = Catalog.current
    local searching = c and c.predicate and ns.mode == "prices" and ns.window and ns.window:IsShown()
        and not (c.done and c.waitingCount <= 0)
    if not searching then Catalog.Fill(); return end
    if c.startAt and GetTime() < c.startAt then return end
    if c.done then pump(c); showProgress(c); return end
    local start = debugprofilestop and debugprofilestop()
    local budget = InCombatLockdown and InCombatLockdown() and BUDGET_COMBAT or BUDGET
    local names, processed, changed = nameStore(), 0, false
    while c.cursor <= #c.ids do
        local id = c.ids[c.cursor]
        c.cursor, processed = c.cursor + 1, processed + 1
        local wanted = not c.seen[id]
        if wanted and c.class ~= nil then
            -- (known without loading the item)
            local _, _, _, _, _, classID, subClassID = ns.API.Instant(id)
            if classID and (classID ~= c.class or (c.sub ~= nil and subClassID ~= c.sub)) then wanted = false end
        end
        if wanted then
            local entry
            if isLoaded(id) then
                entry = ns.Enrich({ id = id, count = 1 })
                if entry.name == "#" .. id then entry = nil else remember(id, entry.name) end
            elseif names[id] and not c.needsData then entry = lightEntry(id, names[id]) end
            if not entry then
                if not c.waiting[id] then
                    c.waiting[id] = 0; c.waitingCount = c.waitingCount + 1
                    c.ask[#c.ask + 1] = id
                end
            elseif (c.class == nil or entry.classID == c.class) and (c.sub == nil or entry.subClassID == c.sub) and c.predicate(entry) then
                c.rows[#c.rows + 1] = id; c.seen[id] = true; changed = true
            end
        end
        if start then
            if debugprofilestop() - start >= budget then break end
        elseif processed >= 60 then break end
    end
    c.done = c.cursor > #c.ids
    if changed or c.done then ns.viewDirty = true end
    pump(c)
    -- the count moves also while nothing new is found
    showProgress(c)
end
-- Left click: show or hide the price graph. Right click: search in the auction house buy panel.
function Catalog.Click(id, mouse)
    if not id then return end
    if mouse == "RightButton" then ns.AuctionTrade.SearchItemID(id); return end
    Catalog.selected = Catalog.selected ~= id and id or nil
    ns.Refresh()
end
