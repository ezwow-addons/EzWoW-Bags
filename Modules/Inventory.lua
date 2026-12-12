local _, ns = ...
local API = ns.API
local scanTooltip
local tooltipCache = {}
local snapshotCounts = setmetatable({}, { __mode = "k" })
local tooltipCounts, countRevision = {}, {}
local countEpoch, countSize = 0, 0
local updateTooltipCounts
ns.tooltipCountVersion = 0
ns.waitingInventory = {}
-- A note describes an item type across the player's characters, independently of its slots.
function ns.GetItemNote(id)
    local notes = ns.db and ns.db.itemNotes
    local note = type(notes) == "table" and notes[id]
    if type(note) == "string" and note ~= "" then return note end
end

function ns.SetItemNote(id, text)
    if not ns.db or type(id) ~= "number" or id < 1 or id ~= math.floor(id) or type(text) ~= "string" then return end
    text = text:gsub("[%z\1-\31\127]", " "):match("^%s*(.-)%s*$")
    local note = text ~= "" and text or nil
    if ns.GetItemNote(id) == note then return end
    if type(ns.db.itemNotes) ~= "table" then ns.db.itemNotes = {} end
    ns.db.itemNotes[id] = note
    ns.tooltipCountVersion = ns.tooltipCountVersion + 1
    ns.Refresh()
end

-- Short profession names: { koKR, enUS, deDE, frFR, esES, ruRU, zhCN, zhTW }
ns.professions = {
    [171] = { "연금", "Alchemy", "Alchemie", "Alchimie", "Alquimia", "Алхимия", "炼金", "鍊金" },
    [164] = { "대장", "Smithing", "Schmied", "Forge", "Herrería", "Кузнечное", "锻造", "鍛造" },
    [165] = { "가죽", "Leather", "Leder", "Cuir", "Peletería", "Кожевничество", "制皮", "製皮" },
    [197] = { "재봉", "Tailoring", "Schneiderei", "Couture", "Sastrería", "Портняжное", "裁缝", "裁縫" },
    [202] = { "기공", "Engineering", "Ingenieur", "Ingénierie", "Ingeniería", "Инженерия", "工程", "工程" },
    [333] = { "마부", "Enchanting", "Verzauberkunst", "Enchantement", "Encantamiento", "Наложение чар", "附魔", "附魔" },
    [185] = { "요리", "Cooking", "Kochkunst", "Cuisine", "Cocina", "Кулинария", "烹饪", "烹飪" },
    [129] = { "응급", "First Aid", "Erste Hilfe", "Secourisme", "Primeros auxilios", "Первая помощь", "急救", "急救" },
    [186] = { "채광", "Mining", "Bergbau", "Minage", "Minería", "Горное дело", "采矿", "採礦" },
    [755] = { "보석", "Jewels", "Juwelier", "Joaillerie", "Joyería", "Ювелирное", "珠宝", "珠寶" },
    [182] = { "약초", "Herbalism", "Kräuterkunde", "Herboristerie", "Herboristería", "Травничество", "草药", "草藥" },
    [356] = { "낚시", "Fishing", "Angeln", "Pêche", "Pesca", "Рыбная ловля", "钓鱼", "釣魚" },
    [393] = { "무두", "Skinning", "Kürschnerei", "Dépeçage", "Desuello", "Снятие шкур", "剥皮", "剝皮" },
}
function ns.ProfessionText(id)
    local row = ns.professions[id]
    if not row then return tostring(id) end
    return row[ns.LangIndex()] or row[2]
end
-- what a search looks at: name, type and the professions that use the item
function ns.SetSearchText(e)
    local uses, text = ns.ReagentUses[e.id], {}
    if uses then for _, skill in ipairs(uses) do text[#text + 1] = ns.ProfessionText(skill) end end
    e.professionText = table.concat(text, "/")
    e.searchText = table.concat({ e.name, e.type, e.subType, e.professionText, e.quest and ns.T("quest") or "" }, " ")
end
function ns.Enrich(e)
    local name, link, quality, level, _, itemType, subType, _, equipLoc, icon, sellPrice, classID, subClassID, bindType = API.Info(e.link or e.id)
    if not classID or not equipLoc then
        local _, instantType, instantSub, instantLoc, instantIcon, instantClass, instantSubclass = API.Instant(e.link or e.id)
        itemType, subType, equipLoc = itemType or instantType, subType or instantSub, equipLoc or instantLoc
        icon, classID, subClassID = icon or instantIcon, classID or instantClass, subClassID or instantSubclass
    end
    if not classID then
        local classFn = (C_Item and C_Item.GetItemClassInfo) or GetItemClassInfo
        if classFn then
            for _, id in ipairs({ 0, 2, 4, 7, 9, 12, 13 }) do
                if classFn(id) == itemType then classID = id; break end
            end
        end
    end
    e.link = e.link or link or ("item:" .. tostring(e.id))
    e.name, e.quality, e.level = name or e.name or ("#" .. e.id), quality or e.quality or 1, level or e.level or 0
    e.type, e.subType, e.classID, e.subClassID = itemType or e.type or "", subType or e.subType or "", classID or e.classID, subClassID or e.subClassID
    e.icon, e.equipLoc, e.sellPrice = icon or e.icon, equipLoc or e.equipLoc, sellPrice or e.sellPrice
    e.bindType = bindType or e.bindType
    ns.SetSearchText(e)
    return e
end
local function tooltipFlags(e)
    local key = e.link .. ":" .. tostring(e.bound)
    local cached = tooltipCache[key]
    if cached then
        e.quest, e.bound, e.bindType = e.quest or cached.quest, e.bound or cached.bound, cached.bindType or e.bindType
        e.startsQuest = cached.startsQuest
        return
    end
    if not scanTooltip then
        scanTooltip = CreateFrame("GameTooltip", "EzWoWBagsScanner", UIParent, "GameTooltipTemplate")
    end
    scanTooltip:SetOwner(UIParent, "ANCHOR_NONE"); scanTooltip:ClearLines()
    scanTooltip:SetBagItem(e.bag, e.slot)
    local bind, bound = ITEM_BIND_ON_EQUIP, ITEM_SOULBOUND
    for i = 2, scanTooltip:NumLines() do
        local fs = _G["EzWoWBagsScannerTextLeft" .. i]
        local text = fs and fs:GetText()
        if text and (not issecretvalue or not issecretvalue(text)) then
            if bind and text == bind then e.bindType = 2 end
            if bound and text == bound then e.bound = true end
            if ITEM_BIND_QUEST and text == ITEM_BIND_QUEST then e.quest = true end
            if ITEM_STARTS_QUEST and text == ITEM_STARTS_QUEST then e.startsQuest = true end
        end
    end
    scanTooltip:Hide()
    if e.name ~= "#" .. e.id then tooltipCache[key] = { quest = e.quest, bound = e.bound, bindType = e.bindType, startsQuest = e.startsQuest } end
end
function ns.ScanStorage(storage)
    if storage == "bank" and not ns.state.bank then return end
    local bagIDs = API.Bags(storage)
    if storage == "bank" then
        local total = 0
        for _, bag in ipairs(bagIDs) do total = total + API.Slots(bag) end
        if total == 0 then ns.Dirty(); return end -- Preserve the cache while payloads arrive.
    end
    local snapshot = { items = {}, free = {}, containers = {}, time = time(), layout = API.ModernBank() and "tabs" or "legacy" }
    local counts = {}
    local isBag = storage == "bags"
    for _, bag in ipairs(bagIDs) do
        local slots = API.Slots(bag)
        local free, family = API.Free(bag)
        if slots > 0 then
            local container = { bag = bag, slots = slots, free = free or 0, family = family or 0, icon = API.BagIcon(bag) }
            container.kind = ns.BagKind(container, storage)
            snapshot.containers[#snapshot.containers + 1] = container
        end
        for slot = 1, slots do
            local item = API.Item(bag, slot)
            if item and item.id and item.link then
                item.bag, item.slot = bag, slot
                local questFn = API.Container("GetContainerItemQuestInfo")
                if questFn then
                    local quest = questFn(bag, slot)
                    item.quest = type(quest) == "table" and (quest.isQuestItem == true or quest.isQuestItem == 1 or quest.questID ~= nil) or quest == true or quest == 1
                    -- The client reports the quest only once it is accepted (isActive)
                    item.questActive = type(quest) == "table" and quest.questID ~= nil and quest.isActive and true or nil
                    item.questStart = type(quest) == "table" and quest.questID ~= nil and not quest.isActive or nil
                end
                ns.Enrich(item)
                if item.name == "#" .. item.id then ns.waitingInventory[item.id] = true end
                tooltipFlags(item)
                -- "!" on items that start a quest not accepted yet (tooltip line when the API has no quest)
                if item.startsQuest and not item.questActive then item.questStart = true end
                if isBag then
                    if ns.hasInitialScan and GetTime() >= (ns.baselineUntil or 0) and not ns.seen[item.id] then ns.newItems[item.id] = true end
                    ns.seen[item.id] = true
                end
                snapshot.items[#snapshot.items + 1] = item
                counts[item.id] = (counts[item.id] or 0) + item.count
            elseif not item then
                snapshot.free[#snapshot.free + 1] = { bag = bag, slot = slot, empty = true, count = 0, family = family or 0 }
            end
        end
    end
    if isBag then
        local total = API.Container("CalculateTotalNumberOfFreeBagSlots")
        if total then
            local ok, count = pcall(total)
            if ok and type(count) == "number" and count >= 0 then snapshot.totalFree = count end
        end
    end
    local char = ns.db.characters[ns.player] or { realm = ns.realm }
    if ns.realm ~= "" then char.realm = ns.realm end
    char.guid = UnitGUID and UnitGUID("player") or char.guid
    if UnitClass then local _, class = UnitClass("player"); char.class = class end
    if UnitRace then local _, race = UnitRace("player"); char.race = race end
    if UnitSex then char.sex = UnitSex("player") end
    updateTooltipCounts(char[storage], counts, storage == "bank", snapshot.time)
    char[storage], char.money, char.seen = snapshot, GetMoney(), time()
    ns.db.characters[ns.player] = char
    snapshotCounts[snapshot] = counts
    ns.tooltipCountVersion = ns.tooltipCountVersion + 1
    if char.currencies == nil then ns.SaveCurrencies() end
    if isBag then ns.hasInitialScan = true end
    return snapshot
end
-- The currencies shown on the backpack (the game's currency window, "Show on Backpack"), kept per character so
-- another character's bags show theirs too (2026-12-04 user: "가방에 주화들 보여줘야겟다", under the gold).
function ns.ReadCurrencies()
    local list = {}
    local info = C_CurrencyInfo and C_CurrencyInfo.GetBackpackCurrencyInfo
    local old = _G.GetBackpackCurrencyInfo
    if type(info) ~= "function" and type(old) ~= "function" then return nil end
    for i = 1, 20 do
        local id, name, icon, count
        if type(info) == "function" then
            local ok, c = pcall(info, i)
            if not ok or type(c) ~= "table" then break end
            id, name, icon, count = c.currencyTypesID, c.name, c.iconFileID, c.quantity
        else
            local ok, n, q, ic, cid = pcall(old, i)
            if not ok or n == nil then break end
            id, name, icon, count = cid, n, ic, q
        end
        count = tonumber(count)
        if count and count == count then
            list[#list + 1] = { id = tonumber(id), name = type(name) == "string" and name or nil,
                icon = (type(icon) == "number" or type(icon) == "string") and icon or nil,
                count = math.max(0, math.min(2000000000, math.floor(count))) }
        end
    end
    return list
end
-- Saved for this character (once it has been scanned); true when the list changed.
function ns.SaveCurrencies()
    local list = ns.ReadCurrencies()
    local char = list and ns.db and ns.db.characters[ns.player]
    if not char then return false end
    local function key(t)
        local parts = {}
        for i, c in ipairs(t or {}) do parts[i] = tostring(c.id) .. ":" .. tostring(c.count) .. ":" .. tostring(c.icon) end
        return table.concat(parts, ",")
    end
    local changed = type(char.currencies) ~= "table" or key(char.currencies) ~= key(list)
    char.currencies = list
    return changed
end
function ns.BagKind(container, storage)
    if container.kind then return container.kind end
    if storage == "bags" then
        if container.bag == API.Keyring() then return "keys" end
        if container.bag == API.ReagentBag() then return "reagent" end
    end
    return (container.family or 0) ~= 0 and "special" or "general"
end
function ns.FreeSpace(snapshot, storage)
    local summary = { general = 0, reagent = 0, special = 0, keys = 0 }
    local containers = snapshot and snapshot.containers or {}
    if #containers > 0 then
        for _, container in ipairs(containers) do
            local kind = ns.BagKind(container, storage)
            summary[kind] = summary[kind] + (container.free or 0)
        end
    else
        for _, slot in ipairs(snapshot and snapshot.free or {}) do
            local kind = ns.BagKind(slot, storage)
            summary[kind] = summary[kind] + 1
        end
    end
    summary.total = summary.general + summary.reagent + summary.special
    if storage == "bags" and snapshot and snapshot.totalFree ~= nil then summary.total = snapshot.totalFree end
    return summary
end
function ns.BagBarContainers(snapshot, storage)
    local out = {}
    for _, container in ipairs(snapshot and snapshot.containers or {}) do out[#out + 1] = container end
    local function rank(container)
        local kind = ns.BagKind(container, storage)
        if kind == "keys" then return -2 end
        if kind == "reagent" then return -1 end
        return 4 - container.bag
    end
    table.sort(out, function(a, b)
        if storage == "bank" then return a.bag < b.bag end
        return rank(a) < rank(b)
    end)
    return out
end
function ns.Snapshot()
    local char = ns.db.characters[ns.selected]
    return char and char[ns.storage]
end
local function countsFor(snapshot)
    if not snapshot then return nil end
    local counts = snapshotCounts[snapshot]
    if not counts then
        counts = {}
        for _, item in ipairs(type(snapshot.items) == "table" and snapshot.items or {}) do
            local id = type(item) == "table" and tonumber(item.id)
            local count = id and tonumber(item.count)
            if count then counts[id] = (counts[id] or 0) + count end
        end
        snapshotCounts[snapshot] = counts
    end
    return counts
end

updateTooltipCounts = function(previous, counts, bank, stamp)
    local old = countsFor(previous)
    local refreshBankTime = bank and previous and previous.time ~= stamp
    local function invalidate(id)
        if tooltipCounts[id] then
            tooltipCounts[id], countSize = nil, countSize - 1
        end
        countRevision[id] = (countRevision[id] or 0) + 1
    end
    for id, count in pairs(old or {}) do
        if counts[id] ~= count or refreshBankTime then invalidate(id) end
    end
    for id in pairs(counts) do
        if not old or old[id] == nil then invalidate(id) end
    end
end

function ns.PrepareTooltipCounts()
    for _, char in pairs(ns.db.characters) do
        if char.realm == ns.realm then
            countsFor(char.bags)
            countsFor(char.bank)
        end
    end
    tooltipCounts, countRevision, countSize = {}, {}, 0
    countEpoch = countEpoch + 1
    ns.tooltipCountVersion = ns.tooltipCountVersion + 1
end

function ns.TooltipCountsRevision(id)
    return countEpoch, countRevision[id] or 0
end

function ns.CachedCounts(id)
    local cached = id and tooltipCounts[id]
    if cached then return cached end
    local out = {}
    for key, char in pairs(ns.db.characters) do
        if char.realm == ns.realm then
            local bagCounts, bankCounts = countsFor(char.bags), countsFor(char.bank)
            local bags = bagCounts and bagCounts[id] or 0
            local bank = bankCounts and bankCounts[id] or 0
            if bags + bank > 0 then out[#out + 1] = { key = key, bags = bags, bank = bank, bankTime = char.bank and char.bank.time } end
        end
    end
    table.sort(out, function(a, b) return a.key < b.key end)
    if id then
        if countSize >= 512 then tooltipCounts, countSize = {}, 0 end
        tooltipCounts[id], countSize = out, countSize + 1
    end
    return out
end
-- The reagent bag is a section of its own (2026-12-05, user): what sits there shows apart from the rest, before
-- every other rule. "Disable" on its header puts those items back into their sections.
function ns.InReagentSection(e)
    local reagent = API.ReagentBag()
    return ns.storage == "bags" and reagent ~= nil and e.bag == reagent and not ns.CategoryConfig("reagentBag").disabled
end
function ns.Category(e)
    if ns.InReagentSection(e) then return "reagentBag" end
    local assigned = ns.cfg.assignments[e.id]
    if assigned then
        for _, c in ipairs(ns.cfg.custom) do if c.id == assigned then return assigned end end
    end
    for _, c in ipairs(ns.cfg.custom) do
        if c.query and c.query ~= "" then
            ns.customPredicates = ns.customPredicates or {}
            local cached = ns.customPredicates[c.id]
            if not cached or cached.query ~= c.query then
                cached = { query = c.query, match = ns.Search.Compile(c.query) }
                ns.customPredicates[c.id] = cached
            end
            local match = cached.match
            if match and match(e) then return c.id end
        end
    end
    if ns.cfg.newSection and ns.storage == "bags" and ns.selected == ns.player and ns.newItems[e.id] then return "new" end
    if e.quest or e.classID == 12 then return "quest" end
    if e.bag == API.Keyring() or e.classID == 13 then return "keys" end
    if e.quality == 0 then return "junk" end
    if e.classID == 9 then return "recipe" end
    if API.IsEquipment(e) then return "equipment" end
    if e.classID == 0 then return "consumable" end
    if ns.ReagentUses[e.id] or e.classID == 7 then return "materials" end
    return "other"
end
function ns.ItemTag(e)
    if e.quest or e.classID == 12 then return ns.T("questTag") end
    if e.bindType == 2 and not e.bound then return ns.T("boe") end
    if e.classID == 9 then return ns.T("recipeTag") end
    return e.professionText or ""
end
