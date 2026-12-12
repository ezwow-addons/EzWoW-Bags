local _, ns = ...
local Cart = {}
ns.AuctionCart = Cart

local function finite(value)
    if issecretvalue and issecretvalue(value) then return nil end
    local n = tonumber(value)
    return n and n == n and math.abs(n) < math.huge and n or nil
end

local function price(value)
    local n = finite(value)
    return n and n > 0 and n or nil
end

local function plainText(value)
    if issecretvalue and issecretvalue(value) then return nil end
    return type(value) == "string" and value ~= "" and value or nil
end

function Cart.Key(key)
    if type(key) ~= "table" or (issecretvalue and issecretvalue(key)) then return nil end
    local id = finite(key.itemID)
    if not id or id < 1 or id ~= math.floor(id) then return nil end
    local level, suffix, species = finite(key.itemLevel) or 0, finite(key.itemSuffix) or 0, finite(key.battlePetSpeciesID) or 0
    return table.concat({id, level, suffix, species}, ":"), id, level, suffix, species
end

local function market(create)
    local all = ns.db and ns.db.auctionCart
    if type(all) ~= "table" or not ns.market then return nil end
    local entries = all[ns.market]
    if type(entries) == "table" then return entries end
    if create then
        entries = {}
        all[ns.market] = entries
        return entries
    end
end

function Cart.Save(key, name, quantity, seenPrice, commodity, link)
    local stamp, id, level, suffix, species = Cart.Key(key)
    if not stamp then return end
    local entries = market(true)
    if not entries then return end
    local entry = entries[stamp]
    if not entry then
        entry = { id = id, key = stamp, savedAt = time(),
            itemKey = { itemID = id, itemLevel = level, itemSuffix = suffix, battlePetSpeciesID = species } }
        entries[stamp] = entry
    end
    entry.name = plainText(name) or entry.name
    entry.link = plainText(link) or entry.link
    entry.quantity = math.max(1, math.floor(finite(quantity) or 1))
    if not (issecretvalue and issecretvalue(commodity)) and type(commodity) == "boolean" then
        entry.commodity = commodity
    end
    local unit = price(seenPrice)
    if unit then
        entry.savedPrice = entry.savedPrice or unit
        entry.lastPrice, entry.checkedAt = unit, time()
    end
    return entry
end

function Cart.Observe(key, seenPrice)
    local stamp = Cart.Key(key)
    local entries = market()
    local entry = entries and stamp and entries[stamp]
    if entry then
        entry.checkedAt, entry.lastPrice = time(), price(seenPrice)
    end
end

function Cart.Entries()
    local list = {}
    for _, entry in pairs(market() or {}) do
        if type(entry) == "table" and type(entry.key) == "string" and Cart.Key(entry.itemKey) == entry.key then
            list[#list + 1] = entry
        end
    end
    table.sort(list, function(a, b)
        if a.savedAt ~= b.savedAt then return (a.savedAt or 0) > (b.savedAt or 0) end
        return a.key < b.key
    end)
    return list
end

function Cart.Recent(entry)
    local key = entry.itemKey
    -- The general item history has no variant information. An exact variant
    -- only uses that history if the auction house marked it as a commodity.
    if entry.commodity or (key.itemLevel == 0 and key.itemSuffix == 0 and key.battlePetSpeciesID == 0) then
        local quote = ns.Price and ns.Price(entry.id)
        local observed = quote and finite(quote.time)
        local unit = quote and price(quote.unit)
        if unit and observed and observed > (entry.checkedAt or 0) then return unit, observed end
    end
    return entry.lastPrice, entry.checkedAt
end

function Cart.Remove(key)
    local entries = market()
    if entries then entries[key] = nil end
end

function Cart.MergeMarket(all, from, to)
    local losing = all[from]
    if type(losing) ~= "table" then return end
    local keeping = type(all[to]) == "table" and all[to] or {}
    for key, entry in pairs(losing) do
        if keeping[key] == nil then keeping[key] = entry end
    end
    all[to], all[from] = keeping, nil
end
