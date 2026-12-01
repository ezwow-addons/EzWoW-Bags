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
local ASK_FRAME = 16                        -- names asked for in a frame (the ones the client has are free)
local ASK_GAP, ASK_BATCH, ASK_TRIES = 1, 60, 3  -- item names that did not come: asked again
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
        waiting = {}, waitingCount = 0, seen = {}, known = {} }
    Catalog.current = c
    plainList(c)
    c.total = #c.ids
    if query:match("^%s*$") and c.class == nil then
        c.rows, c.done = c.ids, true -- No item-info requests are needed just to list prices.
    else
        for _, id in ipairs(c.ids) do c.known[id] = true end
        c.predicate, c.error = ns.Search.Compile(query)
        c.done = not c.predicate
        c.startAt = GetTime() + .2 -- Debounce typing before querying item metadata.
    end
    return c
end
local function settle(c, id, again)
    if not c.waiting[id] then return end
    if c.waiting[id] ~= "left" then c.waitingCount = c.waitingCount - 1 end
    c.waiting[id] = nil
    if again then c.ids[#c.ids + 1] = id; c.done = false end
end
function Catalog.MetadataReady(id)
    local c = Catalog.current
    if c then settle(c, id, true) end
end
-- the game has no such item: not waited for any more
function Catalog.MetadataFailed(id)
    local c = Catalog.current
    if c then settle(c, id, false) end
end
-- Items looked through so far, or nil when all are (an item whose name is still loading counts as not yet).
function Catalog.StatusText(c)
    if not c.predicate then return nil end
    local left = math.max(0, #c.ids - c.cursor + 1) + c.waitingCount
    if left <= 0 then return nil end
    return ns.T("search") .. " … " .. math.max(0, c.total - left) .. "/" .. c.total
end
-- names that were asked for and did not come yet: asked again a few at a time, then left
local function askAgain(c)
    local clock = GetTime()
    if c.waitingCount <= 0 or clock < (c.askAt or 0) then return end
    c.askAt = clock + ASK_GAP
    local ask = C_Item and C_Item.RequestLoadItemDataByID
    local asked = 0
    for id, tries in pairs(c.waiting) do
        if tries ~= "left" then
            if tries >= ASK_TRIES then
                c.waiting[id] = "left"; c.waitingCount = c.waitingCount - 1 -- (still taken when its name comes)
            elseif asked < ASK_BATCH then
                asked = asked + 1
                c.waiting[id] = tries + 1
                if ask then pcall(ask, id) end
            end
        end
    end
    if c.waitingCount <= 0 then ns.viewDirty = true end
end
function Catalog.Tick()
    local c = Catalog.current
    if not c or not c.predicate or ns.mode ~= "prices" or not ns.window or not ns.window:IsShown() then return end
    if c.startAt and GetTime() < c.startAt then return end
    if c.done then askAgain(c); return end
    local start = debugprofilestop and debugprofilestop()
    local budget = InCombatLockdown and InCombatLockdown() and BUDGET_COMBAT or BUDGET
    local isCached = C_Item and C_Item.IsItemDataCachedByID
    local processed, asked, changed = 0, 0, false
    while c.cursor <= #c.ids and asked < ASK_FRAME do
        local id = c.ids[c.cursor]
        c.cursor, processed = c.cursor + 1, processed + 1
        local wanted = not c.seen[id]
        if wanted and c.class ~= nil then
            -- (known without loading the item)
            local _, _, _, _, _, classID, subClassID = ns.API.Instant(id)
            if classID and (classID ~= c.class or (c.sub ~= nil and subClassID ~= c.sub)) then wanted = false end
        end
        if wanted then
            if isCached and not isCached(id) then asked = asked + 1 end
            local entry = ns.Enrich({ id = id, count = 1 })
            if entry.name == "#" .. id and not c.waiting[id] then c.waiting[id] = 0; c.waitingCount = c.waitingCount + 1 end
            if (c.class == nil or entry.classID == c.class) and (c.sub == nil or entry.subClassID == c.sub) and c.predicate(entry) then
                c.rows[#c.rows + 1] = id; c.seen[id] = true; changed = true
            end
        end
        if start then
            if debugprofilestop() - start >= budget then break end
        elseif processed >= ASK_FRAME then break end
    end
    c.done = c.cursor > #c.ids
    if changed or c.done then ns.viewDirty = true end
    -- the count moves also while nothing new is found
    if GetTime() >= (c.textAt or 0) then
        c.textAt = GetTime() + .1
        local text = Catalog.StatusText(c)
        if text and ns.window.status then ns.window.status:SetText(text) end
    end
end
-- Left click: show or hide the price graph. Right click: search in the auction house buy panel.
function Catalog.Click(id, mouse)
    if not id then return end
    if mouse == "RightButton" then ns.AuctionTrade.SearchItemID(id); return end
    Catalog.selected = Catalog.selected ~= id and id or nil
    ns.Refresh()
end
