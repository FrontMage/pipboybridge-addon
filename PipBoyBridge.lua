local ADDON = "PipBoyBridge"

PipBoyBridgeDB = PipBoyBridgeDB or {}

local defaults = {
  enabled = true,
  rate = 0.5,
  overlay_rate = 1.0,
  bind_ip = "0.0.0.0",
  bind_port = 38442,
  auto_bind = true,
  bind_key = "F8",
}

local OVERLAY_HEARTBEAT_SEC = 8
local BAG_DEBOUNCE_SEC = 0.20
local BAG_HEARTBEAT_SEC = 20

local _, _, _, client_build = GetBuildInfo()
client_build = tonumber(client_build) or 11200

local state = {
  elapsed = 0,
  overlay_elapsed = 0,
  overlay_retry_elapsed = 0,
  overlay_retry_map = "",
  initialized = false,
  last_overlay_hash = "",
  last_overlay_map = "",
  last_x = nil,
  last_y = nil,
  last_move_facing = nil,
  rotate_minimap = false,
  minimaparrow = nil,
  ime_focus = false,
  ime_box = nil,
  ime_box_name = "",
  chat_hooked = false,
  last_ime_seq = 0,
  last_item_use_seq = 0,
  last_item_use_ok = true,
  last_item_use_warn = 0,
  last_publish_ok = true,
  last_publish_warn = 0,
  last_overlay_send_time = 0,
  bag_dirty = true,
  bag_debounce_elapsed = 0,
  bag_rev = 0,
  last_bag_hash = "",
  last_bag_send_time = 0,
  last_bag_item_count = 0,
  last_bag_publish_ok = true,
  last_bag_warn = 0,
}

local frame = CreateFrame("Frame", "PipBoyBridgeFrame")

BINDING_HEADER_PIPBOYBRIDGE = "PipBoyBridge"
BINDING_NAME_PIPBOY_USE_QUEUED_ITEM = "Use Queued PipBoy Item"

local function msg(text)
  if DEFAULT_CHAT_FRAME then
    DEFAULT_CHAT_FRAME:AddMessage("|cff66ccff" .. ADDON .. "|r: " .. tostring(text))
  end
end

local function clamp_rate(v)
  if v < 0.5 then
    return 0.5
  end
  if v > 1.0 then
    return 1.0
  end
  return v
end

local function json_escape(s)
  s = tostring(s or "")
  s = string.gsub(s, "\\", "\\\\")
  s = string.gsub(s, "\"", "\\\"")
  s = string.gsub(s, "\n", "\\n")
  s = string.gsub(s, "\r", "\\r")
  return s
end

local function ensure_defaults()
  for k, v in pairs(defaults) do
    if PipBoyBridgeDB[k] == nil then
      PipBoyBridgeDB[k] = v
    end
  end
  PipBoyBridgeDB.rate = clamp_rate(tonumber(PipBoyBridgeDB.rate) or defaults.rate)
  PipBoyBridgeDB.overlay_rate = clamp_rate(tonumber(PipBoyBridgeDB.overlay_rate) or defaults.overlay_rate)
  PipBoyBridgeDB.bind_port = math.floor(tonumber(PipBoyBridgeDB.bind_port) or defaults.bind_port)
  if PipBoyBridgeDB.bind_port < 1024 or PipBoyBridgeDB.bind_port > 65535 then
    PipBoyBridgeDB.bind_port = defaults.bind_port
  end
  PipBoyBridgeDB.auto_bind = PipBoyBridgeDB.auto_bind and true or false
  PipBoyBridgeDB.bind_key = string.upper(tostring(PipBoyBridgeDB.bind_key or defaults.bind_key))
end

local function native_ok_value(ret)
  if ret == nil or ret == false then
    return false
  end
  if ret == 0 or ret == "0" then
    return false
  end
  return true
end

local function now_millis()
  return math.floor(GetTime() * 1000)
end

local function update_rotate_minimap()
  -- Vanilla 1.12 does not expose rotateMinimap CVar.
  if client_build <= 11200 then
    state.rotate_minimap = false
    return
  end

  if not GetCVar then
    state.rotate_minimap = false
    return
  end

  local ok, value = pcall(GetCVar, "rotateMinimap")
  if ok and value ~= nil and value ~= "" then
    state.rotate_minimap = (value ~= "0")
  else
    state.rotate_minimap = false
  end
end

local function resolve_minimap_arrow()
  if not Minimap or not Minimap.GetChildren then
    return nil
  end

  local children = { Minimap:GetChildren() }
  local guessed = children[9]

  for _, child in ipairs(children) do
    if child and child.IsObjectType and child:IsObjectType("Model") and not child:GetName() then
      local ok, model = pcall(child.GetModel, child)
      if ok and model and string.find(string.lower(model), "interface\\minimap\\minimaparrow") then
        guessed = child
        break
      end
    end
  end

  state.minimaparrow = guessed
  if state.minimaparrow and state.minimaparrow.SetFrameLevel then
    state.minimaparrow:SetFrameLevel(8)
  end
  return state.minimaparrow
end

local function normalize_angle(rad)
  if not rad then
    return nil
  end
  local two_pi = math.pi * 2
  while rad < 0 do
    rad = rad + two_pi
  end
  while rad >= two_pi do
    rad = rad - two_pi
  end
  return rad
end

local function facing_from_movement(x, y)
  if not x or not y then
    return nil
  end
  if state.last_x == nil or state.last_y == nil then
    state.last_x = x
    state.last_y = y
    return state.last_move_facing
  end

  local dx = x - state.last_x
  local dy = y - state.last_y
  state.last_x = x
  state.last_y = y

  if math.abs(dx) < 0.000001 and math.abs(dy) < 0.000001 then
    return state.last_move_facing
  end

  -- Map coordinates: x->right, y->down. Convert to 0°=up convention.
  local derived = normalize_angle(math.atan2(dx, -dy))
  state.last_move_facing = derived
  return derived
end

local function get_player_facing(x, y)
  local direct = nil
  local source = "none"
  if GetPlayerFacing then
    direct = GetPlayerFacing()
    if direct and math.abs(direct) > 0.000001 then
      direct = normalize_angle(direct)
      state.last_move_facing = direct
      return direct, "direct"
    end
  end

  if state.rotate_minimap and MiniMapCompassRing and MiniMapCompassRing.GetFacing then
    direct = (MiniMapCompassRing:GetFacing() * -1)
    if direct and math.abs(direct) > 0.000001 then
      direct = normalize_angle(direct)
      state.last_move_facing = direct
      return direct, "compass"
    end
  end

  local minimaparrow = state.minimaparrow
  if not minimaparrow or not minimaparrow.GetFacing then
    minimaparrow = resolve_minimap_arrow()
  end
  if minimaparrow and minimaparrow.GetFacing then
    direct = minimaparrow:GetFacing()
    if direct and math.abs(direct) > 0.000001 then
      direct = normalize_angle(direct)
      state.last_move_facing = direct
      return direct, "arrow"
    end
  end

  direct = normalize_angle(direct)
  local derived = facing_from_movement(x, y)

  if derived then
    source = "move"
    return derived, source
  end

  if direct then
    source = "direct_zero"
  end
  return direct, source
end

local base64_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local base64_index = {}
do
  for i = 1, string.len(base64_chars) do
    base64_index[string.sub(base64_chars, i, i)] = i - 1
  end
end

local function base64_decode(data)
  if not data or data == "" then
    return ""
  end
  local bytes = {}
  local quartet = {}
  local qn = 0
  local len = string.len(data)

  for i = 1, len do
    local ch = string.sub(data, i, i)
    if ch == "=" or base64_index[ch] ~= nil then
      qn = qn + 1
      quartet[qn] = ch
      if qn == 4 then
        local a = base64_index[quartet[1]] or 0
        local b = base64_index[quartet[2]] or 0
        local c = base64_index[quartet[3]] or 0
        local d = base64_index[quartet[4]] or 0
        local n = (a * 262144) + (b * 4096) + (c * 64) + d
        local b1 = math.mod(math.floor(n / 65536), 256)
        local b2 = math.mod(math.floor(n / 256), 256)
        local b3 = math.mod(n, 256)
        table.insert(bytes, string.char(b1))
        if quartet[3] ~= "=" then
          table.insert(bytes, string.char(b2))
        end
        if quartet[4] ~= "=" then
          table.insert(bytes, string.char(b3))
        end
        qn = 0
      end
    end
  end

  return table.concat(bytes)
end

local function parse_json_int(s, key)
  if not s or s == "" then
    return nil
  end
  local pattern = "\""..key.."\"%s*:%s*(-?%d+)"
  local value = string.match(s, pattern)
  if not value then
    return nil
  end
  return tonumber(value)
end

local function parse_json_string(s, key)
  if not s or s == "" then
    return nil
  end
  local pattern = "\""..key.."\"%s*:%s*\"([^\"]*)\""
  return string.match(s, pattern)
end

local function set_ime_focus(box, box_name)
  state.ime_focus = box and true or false
  state.ime_box = box
  state.ime_box_name = box_name or ""
end

local function hook_chat_editbox()
  if state.chat_hooked then
    return
  end
  if not ChatFrameEditBox then
    return
  end

  local box = ChatFrameEditBox
  local box_name = box:GetName() or "ChatFrameEditBox"
  local orig_on_focus_gained = box:GetScript("OnEditFocusGained")
  local orig_on_focus_lost = box:GetScript("OnEditFocusLost")

  box:SetScript("OnEditFocusGained", function()
    if orig_on_focus_gained then
      orig_on_focus_gained()
    end
    set_ime_focus(box, box_name)
  end)

  box:SetScript("OnEditFocusLost", function()
    if state.ime_box == box then
      set_ime_focus(nil, "")
    end
    if orig_on_focus_lost then
      orig_on_focus_lost()
    end
  end)

  state.chat_hooked = true
end

local function resolve_ime_target_box()
  if state.ime_box then
    return state.ime_box
  end
  if ChatFrameEditBox then
    if ChatFrameEditBox.Show and not ChatFrameEditBox:IsVisible() then
      ChatFrameEditBox:Show()
    end
    if ChatFrameEditBox.SetFocus then
      ChatFrameEditBox:SetFocus()
    end
    set_ime_focus(ChatFrameEditBox, ChatFrameEditBox:GetName() or "ChatFrameEditBox")
    return ChatFrameEditBox
  end
  return nil
end

local function insert_ime_text(text, submit)
  if not text or text == "" then
    return false
  end
  local box = resolve_ime_target_box()
  if not box then
    return false
  end

  if box.Insert then
    box:Insert(text)
  else
    local current = box:GetText() or ""
    box:SetText(current .. text)
    if box.SetCursorPosition then
      box:SetCursorPosition(string.len(current .. text))
    end
  end

  if submit then
    local handled = false
    local on_enter = box.GetScript and box:GetScript("OnEnterPressed") or nil
    if on_enter then
      local old_this = this
      local old_arg1 = arg1
      this = box
      arg1 = "ENTER"
      local ok = pcall(on_enter)
      this = old_this
      arg1 = old_arg1
      handled = ok
    end

    if not handled and box == ChatFrameEditBox and ChatEdit_SendText then
      ChatEdit_SendText(ChatFrameEditBox)
    end

    if box.ClearFocus then
      box:ClearFocus()
    end
  end

  return true
end

local function process_ime_import()
  local raw = nil

  if PipBoy_NativePollIme then
    local ok, ret = pcall(PipBoy_NativePollIme)
    if ok then
      raw = ret
    end
  end

  if not raw or raw == "" then
    return
  end

  local seq = parse_json_int(raw, "seq")
  if not seq or seq <= 0 or seq == state.last_ime_seq then
    return
  end
  state.last_ime_seq = seq

  local text_b64 = parse_json_string(raw, "text_b64")
  if not text_b64 or text_b64 == "" then
    return
  end
  local text = base64_decode(text_b64)
  if not text or text == "" then
    return
  end

  local submit = parse_json_int(raw, "submit")
  insert_ime_text(text, submit and submit ~= 0)
end

function PipBoy_UseQueuedItem()
  local bag = tonumber(PIPBOY_BAG)
  local slot = tonumber(PIPBOY_SLOT)
  if not bag or not slot then
    msg("queued item empty")
    return
  end
  if not UseContainerItem then
    msg("UseContainerItem unavailable")
    return
  end
  UseContainerItem(bag, slot, 1)
end

local function use_bag_item(bag, slot)
  if not bag or not slot then
    return false, "missing bag/slot"
  end
  if bag < 0 or bag > 11 then
    return false, "invalid bag"
  end
  if slot <= 0 or slot > 200 then
    return false, "invalid slot"
  end

  PIPBOY_BAG = bag
  PIPBOY_SLOT = slot

  if not PipBoy_NativeTriggerHotkey then
    return false, "PipBoy_NativeTriggerHotkey unavailable"
  end

  local ok_hotkey, ret_hotkey = pcall(PipBoy_NativeTriggerHotkey)
  if not ok_hotkey then
    return false, tostring(ret_hotkey or "PipBoy_NativeTriggerHotkey failed")
  end
  if ret_hotkey == nil or ret_hotkey == "0" or ret_hotkey == 0 or ret_hotkey == false then
    return false, "PipBoy_NativeTriggerHotkey returned nil/0"
  end
  return true, "PipBoy_NativeTriggerHotkey"
end

local function apply_auto_binding(force)
  local key
  local current
  local ok
  if not PipBoyBridgeDB.auto_bind then
    return false, "auto bind disabled"
  end
  if not SetBinding or not SaveBindings or not GetCurrentBindingSet then
    return false, "binding api unavailable"
  end

  key = string.upper(tostring(PipBoyBridgeDB.bind_key or ""))
  if key == "" then
    return false, "bind key empty"
  end

  if not force and GetBindingAction then
    current = GetBindingAction(key)
    if current == "PIPBOY_USE_QUEUED_ITEM" then
      return true, nil
    end
  end

  ok = SetBinding(key, "PIPBOY_USE_QUEUED_ITEM")
  if not ok then
    return false, "SetBinding failed"
  end
  SaveBindings(GetCurrentBindingSet())
  return true, nil
end

local function process_item_use_import()
  local raw = nil

  if PipBoy_NativePollItemUse then
    local ok, ret = pcall(PipBoy_NativePollItemUse)
    if ok then
      raw = ret
    end
  end

  if not raw or raw == "" then
    return
  end

  local seq = parse_json_int(raw, "seq")
  if not seq or seq <= 0 or seq == state.last_item_use_seq then
    return
  end
  state.last_item_use_seq = seq

  local bag = parse_json_int(raw, "bag")
  local slot = parse_json_int(raw, "slot")
  if not bag or not slot then
    return
  end

  local ok_use, src_or_err = use_bag_item(bag, slot)
  state.last_item_use_ok = ok_use and true or false
  if not ok_use then
    local now = GetTime()
    if (now - state.last_item_use_warn) > 1.5 then
      state.last_item_use_warn = now
      msg(string.format("item use failed bag=%d slot=%d reason=%s", bag, slot, tostring(src_or_err)))
    end
  end
end

local function build_overlay_payload()
  SetMapToCurrentZone()
  local map = GetMapInfo() or ""
  local zone = GetRealZoneText() or ""
  local count = 0
  local list = {}
  local hash_parts = {}

  if GetNumMapOverlays and GetMapOverlayInfo then
    local num = GetNumMapOverlays() or 0
    for i = 1, num do
      local tex, width, height, offsetX, offsetY = GetMapOverlayInfo(i)
      if tex and width and height and offsetX and offsetY then
        count = count + 1
        list[count] = string.format(
          "{\"tex\":\"%s\",\"x\":%d,\"y\":%d,\"w\":%d,\"h\":%d}",
          json_escape(tex),
          math.floor(offsetX),
          math.floor(offsetY),
          math.floor(width),
          math.floor(height)
        )
        hash_parts[count] = list[count]
      end
    end
  end

  local overlays_json = table.concat(list, ",")
  local hash = map .. "|" .. zone .. "|" .. tostring(count) .. "|" .. table.concat(hash_parts, ";")
  local payload = string.format(
    "{\"type\":\"map_overlay_sync\",\"ts\":%d,\"map\":\"%s\",\"zone\":\"%s\",\"count\":%d,\"overlays\":[%s]}",
    now_millis(),
    json_escape(map),
    json_escape(zone),
    count,
    overlays_json
  )

  return payload, hash, map, count
end

local function publish_overlay(force)
  if not PipBoyBridgeDB.enabled then
    return
  end

  local payload, hash, map, count = build_overlay_payload()
  if not payload then
    return
  end

  if state.overlay_retry_map ~= map then
    state.overlay_retry_map = map
    state.overlay_retry_elapsed = 0
  end

  if count and count == 0 and RequestMapOverlayInfo and state.overlay_retry_elapsed >= 5 then
    pcall(RequestMapOverlayInfo)
    state.overlay_retry_elapsed = 0
    force = true
  end

  local now_sec = GetTime()
  if (not force) and state.last_overlay_send_time > 0 and (now_sec - state.last_overlay_send_time) >= OVERLAY_HEARTBEAT_SEC then
    force = true
  end

  if (not force) and hash == state.last_overlay_hash and map == state.last_overlay_map then
    return
  end

  state.last_overlay_hash = hash
  state.last_overlay_map = map
  if PipBoy_PublishOverlay(payload) then
    state.last_overlay_send_time = now_sec
  end
end

local function item_id_from_link(link)
  if not link then
    return 0
  end
  local id = tonumber(string.match(link, "item:(%d+)"))
  return id or 0
end

local aux_info_module = nil
local aux_info_module_checked = false

local function get_aux_info_module()
  if aux_info_module_checked then
    return aux_info_module
  end
  aux_info_module_checked = true
  if not require then
    return nil
  end
  local ok, mod = pcall(require, "aux.util.info")
  if ok and type(mod) == "table" then
    aux_info_module = mod
  end
  return aux_info_module
end

local function apply_getiteminfo(out, query_arg)
  if not GetItemInfo or not query_arg then
    return
  end

  local gi_name, _, gi_quality, _, _, gi_class, gi_subclass, _, gi_equip_loc, _, gi_sell_price = GetItemInfo(query_arg)
  if not gi_name then
    return
  end

  if out.name == "" then
    out.name = gi_name or ""
  end
  if out.quality <= 0 then
    out.quality = tonumber(gi_quality) or 0
  end
  if out.class == "" then
    out.class = gi_class or ""
  end
  if out.subclass == "" then
    out.subclass = gi_subclass or ""
  end
  if out.equip_loc == "" and type(gi_equip_loc) == "string" and gi_equip_loc ~= "" then
    out.equip_loc = gi_equip_loc
  end
  if out.sell_price <= 0 then
    out.sell_price = tonumber(gi_sell_price) or 0
  end
end

local function apply_aux_info(out, item_id)
  if item_id <= 0 then
    return
  end
  local mod = get_aux_info_module()
  if not mod then
    return
  end

  if mod.item and (out.class == "" or out.subclass == "" or out.name == "" or out.quality <= 0 or out.equip_loc == "") then
    local ok_item, item = pcall(mod.item, item_id)
    if ok_item and type(item) == "table" then
      if out.name == "" then out.name = tostring(item.name or "") end
      if out.quality <= 0 then out.quality = tonumber(item.quality) or 0 end
      if out.class == "" then out.class = tostring(item.class or "") end
      if out.subclass == "" then out.subclass = tostring(item.subclass or "") end
      if out.equip_loc == "" then out.equip_loc = tostring(item.slot or "") end
    end
  end

  if out.sell_price <= 0 and mod.merchant_info then
    local ok_sell, sell_price = pcall(mod.merchant_info, item_id)
    if ok_sell then
      out.sell_price = tonumber(sell_price) or 0
    end
  end
end

local function apply_rdbitems_price(out, item_id)
  if out.sell_price > 0 or item_id <= 0 then
    return
  end
  if type(RDbItems) ~= "table" or type(RDbItems.item) ~= "table" then
    return
  end
  local entry = RDbItems.item[item_id]
  if type(entry) ~= "table" then
    return
  end
  out.sell_price = tonumber(entry[4]) or 0
  if out.name == "" then
    local locale_idx = (GetLocale and GetLocale() == "zhCN") and 2 or 1
    out.name = tostring(entry[locale_idx] or "")
  end
end

local function apply_sellvalues_price(out, item_id)
  if out.sell_price > 0 or item_id <= 0 then
    return
  end
  if type(SellValues) ~= "table" then
    return
  end
  out.sell_price = tonumber(SellValues[item_id]) or 0
end

local function resolve_item_meta(item_link, item_id)
  local out = {
    name = "",
    quality = 0,
    class = "",
    subclass = "",
    equip_loc = "",
    sell_price = 0,
  }

  apply_getiteminfo(out, item_link)
  if item_id > 0 then
    apply_getiteminfo(out, item_id)
  end
  apply_aux_info(out, item_id)
  apply_rdbitems_price(out, item_id)
  apply_sellvalues_price(out, item_id)

  if out.quality < 0 then out.quality = 0 end
  if out.sell_price < 0 then out.sell_price = 0 end
  return out
end

local function build_bag_payload(rev)
  local items = {}
  local hash_parts = {}
  local item_count = 0

  for bag = 0, 4 do
    local bag_size = GetContainerNumSlots(bag)
    if bag_size and bag_size > 0 then
      for slot = 1, bag_size do
        local texture, stack_count = GetContainerItemInfo(bag, slot)
        local item_link = GetContainerItemLink(bag, slot)
        if item_link then
          local count = tonumber(stack_count) or 1
          if count < 1 then
            count = 1
          end
          local item_id = item_id_from_link(item_link)
          local icon_tex = texture or ""
          local meta = resolve_item_meta(item_link, item_id)
          local item_name = meta.name or ""
          local item_quality = tonumber(meta.quality) or 0
          local item_class = meta.class or ""
          local item_subclass = meta.subclass or ""
          local item_equip_loc = meta.equip_loc or ""
          local item_sell_price = tonumber(meta.sell_price) or 0

          item_count = item_count + 1
          items[item_count] = string.format(
            "{\"bag\":%d,\"slot\":%d,\"item_id\":%d,\"count\":%d,\"icon_tex\":\"%s\",\"link\":\"%s\",\"name\":\"%s\",\"quality\":%d,\"item_class\":\"%s\",\"item_subclass\":\"%s\",\"equip_loc\":\"%s\",\"sell_price\":%d}",
            bag,
            slot,
            item_id,
            count,
            json_escape(icon_tex),
            json_escape(item_link),
            json_escape(item_name),
            item_quality,
            json_escape(item_class),
            json_escape(item_subclass),
            json_escape(item_equip_loc),
            item_sell_price
          )

          hash_parts[item_count] = string.format(
            "%d:%d:%d:%d:%s",
            bag,
            slot,
            item_id,
            count,
            item_link
          )
        end
      end
    end
  end

  local payload = string.format(
    "{\"type\":\"bag_sync\",\"ts\":%d,\"rev\":%d,\"bank_known\":0,\"item_count\":%d,\"items\":[%s]}",
    now_millis(),
    rev or 1,
    item_count,
    table.concat(items, ",")
  )
  local hash = table.concat(hash_parts, ";")
  return payload, hash, item_count
end

local function publish_bag(force)
  if not PipBoyBridgeDB.enabled then
    return false
  end

  local next_rev = state.bag_rev + 1
  local payload, hash, item_count = build_bag_payload(next_rev)
  if not payload then
    return false
  end

  local now_sec = GetTime()
  if (not force) and hash == state.last_bag_hash and state.last_bag_send_time > 0 and (now_sec - state.last_bag_send_time) < BAG_HEARTBEAT_SEC then
    return true
  end

  local ok = PipBoy_Publish(payload)
  state.last_bag_publish_ok = ok and true or false

  if ok then
    state.bag_rev = next_rev
    state.last_bag_hash = hash
    state.last_bag_send_time = now_sec
    state.last_bag_item_count = item_count or 0
  else
    if (now_sec - state.last_bag_warn) > 5 then
      state.last_bag_warn = now_sec
      msg("bag publish failed; check PipBoyBridge.dll native bridge and UDP bind")
    end
  end
  return ok and true or false
end

function PipBoy_Init(bind_ip, bind_port)
  if bind_ip and bind_ip ~= "" then
    PipBoyBridgeDB.bind_ip = tostring(bind_ip)
  end
  if bind_port then
    local port = math.floor(tonumber(bind_port) or 0)
    if port >= 1024 and port <= 65535 then
      PipBoyBridgeDB.bind_port = port
    end
  end
  PipBoyBridgeDB.enabled = true
  state.initialized = true
  if not PipBoy_NativeInit then
    return false
  end
  local ok, ret = pcall(
    PipBoy_NativeInit,
    PipBoyBridgeDB.bind_ip,
    PipBoyBridgeDB.bind_port,
    1
  )
  if not ok then
    return false
  end
  return native_ok_value(ret)
end

function PipBoy_Publish(payload_json)
  if not PipBoyBridgeDB.enabled then
    return false
  end
  if not payload_json or payload_json == "" then
    return false
  end
  if not PipBoy_NativePublish then
    return false
  end
  local ok, ret = pcall(PipBoy_NativePublish, payload_json)
  if not ok then
    return false
  end
  return native_ok_value(ret)
end

function PipBoy_PublishOverlay(payload_json)
  if not PipBoyBridgeDB.enabled then
    return false
  end
  if not payload_json or payload_json == "" then
    return false
  end
  if not PipBoy_NativePublishOverlay then
    return false
  end
  local ok, ret = pcall(PipBoy_NativePublishOverlay, payload_json)
  if not ok then
    return false
  end
  return native_ok_value(ret)
end

function PipBoy_Shutdown()
  PipBoyBridgeDB.enabled = false
  if not PipBoy_NativeShutdown then
    return false
  end
  local ok, ret = pcall(PipBoy_NativeShutdown)
  if not ok then
    return false
  end
  return native_ok_value(ret)
end

local function build_payload()
  SetMapToCurrentZone()
  local x, y = GetPlayerMapPosition("player")
  if not x or not y then
    return nil
  end
  if x < 0 then x = 0 end
  if y < 0 then y = 0 end
  if x > 1 then x = 1 end
  if y > 1 then y = 1 end

  local zone = GetRealZoneText() or ""
  local map = GetMapInfo() or ""
  local player = UnitName("player") or ""
  local hp = UnitHealth("player") or 0
  local hp_max = UnitHealthMax("player") or 0
  local level = UnitLevel("player") or 0
  local ime_focus = state.ime_focus and 1 or 0
  local ime_box_name = state.ime_box_name or ""
  local facing, facing_src = get_player_facing(x, y)
  local facing_rad = "null"
  local facing_deg = "null"
  if facing then
    facing_rad = string.format("%.6f", facing)
    facing_deg = string.format("%.2f", facing * 57.29577951308232)
  end

  local payload = string.format(
    "{\"type\":\"pos\",\"ts\":%d,\"player\":\"%s\",\"map\":\"%s\",\"zone\":\"%s\",\"x\":%.6f,\"y\":%.6f,\"hp\":%d,\"hp_max\":%d,\"level\":%d,\"facing_rad\":%s,\"facing_deg\":%s,\"facing_src\":\"%s\",\"ime_focus\":%d,\"ime_box\":\"%s\"}",
    now_millis(),
    json_escape(player),
    json_escape(map),
    json_escape(zone),
    x,
    y,
    hp,
    hp_max,
    level,
    facing_rad,
    facing_deg,
    json_escape(facing_src or "none"),
    ime_focus,
    json_escape(ime_box_name)
  )
  return payload
end

local function report_status()
  msg(string.format(
    "enabled=%s rate=%.2fs overlay_rate=%.2fs bind=%s:%d autoBind=%s key=%s publishOK=%s bagOK=%s itemUseOK=%s bagItems=%d bagRev=%d nativeInit=%s nativePub=%s nativeOv=%s nativeIme=%s nativeHotkey=%s nativePing=%s rotateMinimap=%s minimapArrow=%s imeFocus=%s imeBox=%s",
    tostring(PipBoyBridgeDB.enabled),
    PipBoyBridgeDB.rate,
    PipBoyBridgeDB.overlay_rate,
    PipBoyBridgeDB.bind_ip,
    PipBoyBridgeDB.bind_port,
    tostring(PipBoyBridgeDB.auto_bind),
    tostring(PipBoyBridgeDB.bind_key),
    tostring(state.last_publish_ok),
    tostring(state.last_bag_publish_ok),
    tostring(state.last_item_use_ok),
    tonumber(state.last_bag_item_count) or 0,
    tonumber(state.bag_rev) or 0,
    tostring(PipBoy_NativeInit ~= nil),
    tostring(PipBoy_NativePublish ~= nil),
    tostring(PipBoy_NativePublishOverlay ~= nil),
    tostring(PipBoy_NativePollIme ~= nil),
    tostring(PipBoy_NativeTriggerHotkey ~= nil),
    tostring(PipBoy_NativePing ~= nil),
    tostring(state.rotate_minimap),
    tostring(state.minimaparrow ~= nil),
    tostring(state.ime_focus),
    tostring(state.ime_box_name or "")
  ))
end

local function on_update()
  if not PipBoyBridgeDB.enabled then
    return
  end
  hook_chat_editbox()
  process_ime_import()
  process_item_use_import()
  local payload = build_payload()
  if payload then
    local ok = PipBoy_Publish(payload)
    if not ok then
      local now = GetTime()
      if (now - state.last_publish_warn) > 5 then
        state.last_publish_warn = now
        msg("publish failed; check PipBoyBridge.dll native bridge and UDP bind")
      end
    end
    state.last_publish_ok = ok and true or false
  end
end

local function command_handler(input)
  local raw_input = tostring(input or "")
  local cmd, arg = string.match(raw_input, "^(%S+)%s*(.-)$")
  cmd = string.lower(tostring(cmd or ""))
  arg = arg or ""
  if not cmd or cmd == "" then
    report_status()
    return
  end

  if cmd == "on" then
    PipBoyBridgeDB.enabled = true
    PipBoy_Init(PipBoyBridgeDB.bind_ip, PipBoyBridgeDB.bind_port)
    msg("stream enabled")
    return
  end

  if cmd == "off" then
    PipBoy_Shutdown()
    msg("stream disabled")
    return
  end

  if cmd == "rate" then
    local rate = tonumber(arg)
    if not rate then
      msg("usage: /pipboy rate <seconds>")
      return
    end
    PipBoyBridgeDB.rate = clamp_rate(rate)
    msg(string.format("rate set to %.2fs", PipBoyBridgeDB.rate))
    return
  end

  if cmd == "bind" then
    local ip, port = string.match(arg or "", "^(%S+)%s+(%d+)$")
    if not ip or not port then
      msg("usage: /pipboy bind <ip> <port>")
      return
    end
    PipBoyBridgeDB.bind_ip = ip
    PipBoyBridgeDB.bind_port = math.floor(tonumber(port) or defaults.bind_port)
    PipBoy_Init(PipBoyBridgeDB.bind_ip, PipBoyBridgeDB.bind_port)
    msg("bind updated")
    return
  end

  if cmd == "status" then
    report_status()
    return
  end

  if cmd == "autobind" then
    local v = string.lower(tostring(arg or ""))
    if v == "on" then
      PipBoyBridgeDB.auto_bind = true
      local ok, err = apply_auto_binding(true)
      msg(string.format("autobind enabled ok=%s err=%s key=%s", tostring(ok), tostring(err), tostring(PipBoyBridgeDB.bind_key)))
      return
    end
    if v == "off" then
      PipBoyBridgeDB.auto_bind = false
      msg("autobind disabled")
      return
    end
    msg("usage: /pipboy autobind on|off")
    return
  end

  if cmd == "bindkey" then
    local key = string.upper(string.gsub(tostring(arg or ""), "^%s*(.-)%s*$", "%1"))
    if key == "" then
      msg("usage: /pipboy bindkey <KEY>")
      return
    end
    PipBoyBridgeDB.bind_key = key
    local ok, err = apply_auto_binding(true)
    msg(string.format("bindkey=%s ok=%s err=%s", key, tostring(ok), tostring(err)))
    return
  end

  if cmd == "bagsync" then
    state.bag_dirty = true
    state.bag_debounce_elapsed = BAG_DEBOUNCE_SEC
    local ok = publish_bag(true)
    msg(string.format("bag sync forced ok=%s", tostring(ok)))
    return
  end

  if cmd == "ping" then
    if not PipBoy_NativePing then
      msg("native ping unavailable (DLL not registered yet)")
      return
    end
    local ok, ret = pcall(PipBoy_NativePing)
    msg(string.format("native ping called ok=%s ret=%s", tostring(ok), tostring(ret)))
    return
  end

  if cmd == "bindstatus" then
    local key = tostring(PipBoyBridgeDB.bind_key or "F8")
    local action = ""
    if GetBindingAction then
      action = GetBindingAction(key) or ""
    end
    msg(string.format("%s action=%s queued=%s/%s", tostring(key), tostring(action), tostring(PIPBOY_BAG), tostring(PIPBOY_SLOT)))
    return
  end

  msg("commands: /pipboy on|off|rate <sec>|bind <ip> <port>|status|ping|bagsync|bindstatus|autobind on|off|bindkey <KEY>")
end

frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
frame:RegisterEvent("BAG_UPDATE")
frame:SetScript("OnEvent", function()
  local is_first_enter = (event == "PLAYER_ENTERING_WORLD" and not state.initialized)
  ensure_defaults()
  update_rotate_minimap()
  resolve_minimap_arrow()
  hook_chat_editbox()
  if is_first_enter then
    state.initialized = true
    state.bag_dirty = true
    state.bag_debounce_elapsed = 0
    if PipBoyBridgeDB.auto_bind then
      local _, bind_err = apply_auto_binding(false)
      if bind_err then
        msg("autobind: " .. tostring(bind_err))
      end
    end
    local ok = PipBoy_Init(PipBoyBridgeDB.bind_ip, PipBoyBridgeDB.bind_port)
    if ok then
      msg("bridge initialized (native)")
    else
      msg("bridge backend unavailable")
    end
  end

  if state.initialized and PipBoyBridgeDB.enabled then
    if event == "BAG_UPDATE" then
      state.bag_dirty = true
      state.bag_debounce_elapsed = 0
    end
    if event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
      if event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
        state.overlay_retry_elapsed = 0
      end
      publish_overlay(true)
    end
  end
end)

frame:SetScript("OnUpdate", function()
  if not state.initialized then
    return
  end
  state.elapsed = state.elapsed + arg1
  state.overlay_elapsed = state.overlay_elapsed + arg1
  state.overlay_retry_elapsed = state.overlay_retry_elapsed + arg1
  state.bag_debounce_elapsed = state.bag_debounce_elapsed + arg1

  if PipBoyBridgeDB.enabled then
    if state.bag_dirty then
      if state.bag_debounce_elapsed >= BAG_DEBOUNCE_SEC then
        if publish_bag(true) then
          state.bag_dirty = false
        end
        state.bag_debounce_elapsed = 0
      end
    else
      local now_sec = GetTime()
      if state.last_bag_send_time <= 0 or (now_sec - state.last_bag_send_time) >= BAG_HEARTBEAT_SEC then
        publish_bag(true)
      end
    end
  end

  if state.elapsed < PipBoyBridgeDB.rate then
    if state.overlay_elapsed >= PipBoyBridgeDB.overlay_rate then
      state.overlay_elapsed = 0
      publish_overlay(false)
    end
    return
  end
  state.elapsed = 0
  on_update()
  if state.overlay_elapsed >= PipBoyBridgeDB.overlay_rate then
    state.overlay_elapsed = 0
    publish_overlay(false)
  end
end)

SLASH_PIPBOYBRIDGE1 = "/pipboy"
SlashCmdList["PIPBOYBRIDGE"] = command_handler
