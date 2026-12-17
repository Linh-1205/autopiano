--[[ Melochi4Luna - pack_lib.lua
     Đóng gói / nhập kho bài hát để chia sẻ.

     Gói KHÔNG chứa code sheet thô. Mỗi dòng sheet được kiểm tra rồi nén thành 1 token:
         keypress("tuo", x, bpm)      -> ktuo
         keypress("u", 1.5, bpm)      -> hu,1.5
         rest(0.5, bpm)               -> r0.5
         pedalDown() / pedalUp()      -> d / u
         adjustVelocity(0.24)         -> v0.24
     Khi nhập, mỗi token được kiểm tra lại rồi dựng ra dòng sheet chuẩn. Dòng lạ => bỏ cả bài,
     nên gói bị sửa tay cũng không thể chèn thêm lệnh nào vào file bài hát.

     Có 3 loại gói: "ML1" = piano thường (61 phím), "MB1" = Build a Boat (25 phím chữ thường q..n),
     "MS1" = Sky (15 phím y u i o p h j k l ; n m , . /). Boat và Sky chỉ có bấm, giữ nốt và nghỉ (không có lực/pedal).
     Mỗi loại lưu ở thư mục riêng nên bài Boat / Sky không bao giờ lẫn với bài piano thường.

     API: encodeSheet, buildPack, parsePack, install, run ]]

local M = {}

local TAGS = { piano = "ML1", boat = "MB1", sky = "MS1" }
local MODES = { ML1 = "piano", MB1 = "boat", MS1 = "sky" }
M.DIRS = { piano = "AUTOPIANO_CUSTOM_SONGS", boat = "AUTOPIANO_BOAT_SONGS", sky = "AUTOPIANO_SKY_SONGS" }
local TITLES = { piano = "", boat = "Build a Boat ", sky = "Sky " }
-- Sky: 15 phím (3 hàng x 5) từ thấp đến cao = C3..C5, chỉ nốt trắng. Trong gói, mỗi phím được ghi bằng chữ a..o
-- (vị trí 1..15) vì ; và , là ký tự phân tách của gói. Khi nhập sẽ đổi lại đúng phím thật.
local SKY_KEYS = "yuiophjkl;nm,./"
local function skyToPack(keys)
    local out = {}
    for i = 1, #keys do
        local at = SKY_KEYS:find(keys:sub(i, i), 1, true)
        if not at then return nil end
        out[#out + 1] = string.char(96 + at)
    end
    return table.concat(out)
end
local function skyFromPack(keys)
    local out = {}
    for i = 1, #keys do
        local at = keys:byte(i) - 96
        if at < 1 or at > 15 then return nil end
        out[#out + 1] = SKY_KEYS:sub(at, at)
    end
    return table.concat(out)
end
-- phím hợp lệ: chữ, số và !@#$%^&*()  (không có dấu nháy, dấu ; , | nên không thể phá định dạng)
local CLOSE = "]" .. "==" .. "]" -- viết tách để file này không tự chứa chuỗi đóng
local KEY_OK = "^[%w!@#%$%%%^&%*%(%)]+$"
local BOAT_KEY_OK = "^[qwertyuiopasdfghjklzxcvbn]+$" -- đúng 25 phím F#2..F#4: q w e r t y u i o p a s d f g h j k l z x c v b n
local function keyOk(mode, keys)   -- phím trong GÓI (sky: chữ a..o)
    if type(keys) ~= "string" then return false end
    if mode == "sky" then return keys:match("^[a-o]+$") ~= nil end
    return keys:match(mode == "boat" and BOAT_KEY_OK or KEY_OK) ~= nil
end
local function sheetKeyOk(mode, keys)   -- phím trong dòng keypress("...") của sheet
    if mode == "sky" then return type(keys) == "string" and skyToPack(keys) ~= nil and #keys > 0 end
    return keyOk(mode, keys)
end

local function notify(kind, msg)
    local n = _G.AP_Notif
    if n and n.SendNotification then
        pcall(function() n:SendNotification(kind, msg, 3) end)
    else
        print("[AutoPiano] " .. tostring(kind) .. ": " .. tostring(msg))
    end
end

local function trim(s) return (tostring(s):gsub("^%s+", ""):gsub("%s+$", "")) end

-- số không âm, ngắn, hợp lệ (trả lại đúng chuỗi gốc)
local function num(s)
    if type(s) ~= "string" or #s > 12 or not s:match("^%d+%.?%d*$") then return nil end
    local n = tonumber(s)
    if not n or n > 100000 then return nil end
    return s
end

local function sanitizeName(name)
    local s = trim(tostring(name or ""):gsub("[^%w%-_ \128-\255]", "")) -- giữ chữ có dấu (UTF-8)
    s = s:sub(1, 60)
    if utf8 and utf8.len then
        local n = 0
        while #s > 0 and not utf8.len(s) and n < 4 do s = s:sub(1, -2); n = n + 1 end -- cắt dở 1 ký tự
    end
    return trim(s)
end

local function sanitizeCats(str)
    local list, seen = {}, {}
    for raw in tostring(str or ""):gmatch("[^,]+") do
        local c = trim(raw:gsub("[^%w%-_ ]", "")):lower():sub(1, 30)
        if c ~= "" and not seen[c] and #list < 8 then
            seen[c] = true
            list[#list + 1] = c
        end
    end
    return list
end

----------------------------------------------------------------------
-- Sheet -> body (kiểm tra từng dòng)
-- trả về: body, bpmHeader, catHeader   hoặc   nil, lý do
----------------------------------------------------------------------
function M.encodeSheet(text, mode)
    mode = mode or "piano"
    local boat = (mode ~= "piano")   -- chế độ giới hạn (Boat / Sky): chỉ bấm và nghỉ
    local bpm, cats, ops = nil, nil, {}
    for raw in tostring(text):gmatch("[^\r\n]+") do
        local line = trim(raw)
        if line == "" then
            -- bỏ qua
        elseif line:sub(1, 2) == "--" then
            local b = line:match("^%-%-%s*BPM%s*:%s*(%d+)")
            if b then bpm = b end
            local c = line:match("^%-%-%s*CAT%s*:%s*(.+)$")
            if c then cats = c end
        else
            local keys = line:match('^keypress%("([^"]*)",%s*x,%s*bpm%)$')
            local k2, beats = line:match('^keypress%("([^"]*)",%s*([%d%.]+),%s*bpm%)$')
            local r = line:match("^rest%(([%d%.]+),%s*bpm%)$")
            local v = line:match("^adjustVelocity%(([%d%.]+)%)$")
            if keys then
                if not sheetKeyOk(mode, keys) then return nil, boat and (TITLES[mode] .. "mode: key not allowed") or "bad keys" end
                ops[#ops + 1] = "k" .. (mode == "sky" and skyToPack(keys) or keys)
            elseif k2 then
                if not sheetKeyOk(mode, k2) or not num(beats) then return nil, "bad keypress" end
                ops[#ops + 1] = "h" .. (mode == "sky" and skyToPack(k2) or k2) .. "," .. beats
            elseif r then
                if not num(r) then return nil, "bad rest" end
                ops[#ops + 1] = "r" .. r
            elseif v then
                if boat then return nil, "velocity is not supported in " .. TITLES[mode] .. "mode" end
                if not num(v) then return nil, "bad velocity" end
                ops[#ops + 1] = "v" .. v
            elseif line == "pedalDown()" or line == "pedalUp()" then
                if boat then return nil, "pedal is not supported in " .. TITLES[mode] .. "mode" end
                ops[#ops + 1] = (line == "pedalDown()") and "d" or "u"
            elseif line == "finishedSong()" then
                -- tự thêm lại khi giải nén
            else
                return nil, "unsupported line: " .. line:sub(1, 40)
            end
        end
    end
    if #ops == 0 then return nil, "empty sheet" end
    return table.concat(ops, ";"), bpm, cats
end

-- body -> danh sách dòng sheet chuẩn (kiểm tra lại từng token)
local function decodeBody(body, mode)
    mode = mode or "piano"
    local boat = (mode ~= "piano")
    local lines = {}
    for op in tostring(body):gmatch("[^;]+") do
        local t, arg = op:sub(1, 1), op:sub(2)
        if t == "k" then
            if not keyOk(mode, arg) then return nil, "bad data" end
            local real = (mode == "sky") and skyFromPack(arg) or arg
            if not real then return nil, "bad data" end
            lines[#lines + 1] = 'keypress("' .. real .. '", x, bpm)'
        elseif t == "h" then
            local keys, beats = arg:match("^([^,]+),([%d%.]+)$")
            if not keys or not keyOk(mode, keys) or not num(beats) then return nil, "bad data" end
            local real = (mode == "sky") and skyFromPack(keys) or keys
            if not real then return nil, "bad data" end
            lines[#lines + 1] = 'keypress("' .. real .. '", ' .. beats .. ", bpm)"
        elseif t == "r" then
            if not num(arg) then return nil, "bad data" end
            lines[#lines + 1] = "rest(" .. arg .. ", bpm)"
        elseif t == "v" and not boat then
            if not num(arg) then return nil, "bad data" end
            lines[#lines + 1] = "adjustVelocity(" .. arg .. ")"
        elseif t == "d" and arg == "" and not boat then
            lines[#lines + 1] = "pedalDown()"
        elseif t == "u" and arg == "" and not boat then
            lines[#lines + 1] = "pedalUp()"
        else
            return nil, "bad data"
        end
    end
    if #lines == 0 then return nil, "empty song" end
    lines[#lines + 1] = "finishedSong()"
    return lines
end

----------------------------------------------------------------------
-- Tạo gói
--   songs = { { name=, bpm=, cats=(bảng hoặc chuỗi), text=nội dung file bài }, ... }
--   trả về: script, số bài, danh sách bài bị bỏ { {name=, why=}, ... }
----------------------------------------------------------------------
function M.buildPack(songs, mode)
    mode = TAGS[mode] and mode or "piano"
    local src = _G.__AP_PACK_SRC
    if type(src) ~= "string" or src:find(CLOSE, 1, true) then
        return nil, 0, {}, "pack library source missing"
    end
    local out, skipped, count = { TAGS[mode] }, {}, 0
    for _, s in ipairs(songs) do
        local name = sanitizeName(s.name)
        local body, hb, hc = M.encodeSheet(s.text, mode)
        if name ~= "" and body then
            local bpm = hb or tostring(s.bpm or ""):match("^%d+") or "120"
            local cats = sanitizeCats(type(s.cats) == "table" and table.concat(s.cats, ",") or (s.cats or hc or ""))
            if #cats == 1 and cats[1] == "custom" then cats = {} end -- mặc định, không cần ghi
            out[#out + 1] = "S|" .. name .. "|" .. bpm .. "|" .. table.concat(cats, ",")
            out[#out + 1] = body
            count = count + 1
        else
            skipped[#skipped + 1] = { name = tostring(s.name), why = name == "" and "bad name" or tostring(hb) }
        end
    end
    local script = "--[[ Melochi4Luna " .. TITLES[mode] .. "song pack (" .. count .. " song" .. (count == 1 and "" or "s") .. ")\n"
        .. "     Safest: paste this whole text into Import inside Melochi4Luna. It only reads the data, nothing is executed.\n"
        .. "     Or run it directly (loadstring / executor): it only writes song files into " .. M.DIRS[mode] .. ". ]]\n"
        .. "local PACK = [==[\n" .. table.concat(out, "\n") .. "\n" .. CLOSE .. "\n"
        .. "local LIB = [==[\n" .. src .. "\n" .. CLOSE .. "\n"
        .. "local lib = loadstring(LIB)()\n"
        .. "lib.run(PACK)\n"
    return script, count, skipped
end

----------------------------------------------------------------------
-- Đọc gói (text có thể là cả script hoặc chỉ phần dữ liệu). KHÔNG chạy gì cả.
-- trả về: { {name=, bpm=, cats={...}, sheet={dòng...}}, ... }   hoặc   nil, lý do
----------------------------------------------------------------------
function M.parsePack(text)
    text = tostring(text or "")
    local data = text:match("local PACK = %[==%[\r?\n(.-)\r?\n%]==%]") or text
    data = data:gsub("^%s+", "")
    local mode = MODES[data:sub(1, 3)]
    if not mode then return nil, "not a song pack" end
    local lines = {}
    for line in data:gmatch("[^\r\n]+") do lines[#lines + 1] = line end
    local songs, i = {}, 2
    while i <= #lines do
        local name, bpm, cats = lines[i]:match("^S|([^|]*)|(%d*)|(.*)$")
        local body = lines[i + 1]
        if not name or not body then return nil, "damaged pack (line " .. i .. ")" end
        i = i + 2
        local clean = sanitizeName(name)
        local sheet, err = decodeBody(body, mode)
        if not sheet then return nil, err end
        if clean ~= "" then
            songs[#songs + 1] = { name = clean, bpm = (bpm ~= "" and bpm) or "120", cats = sanitizeCats(cats), sheet = sheet }
        end
    end
    if #songs == 0 then return nil, "pack has no songs" end
    songs.mode = mode -- "piano" hoặc "boat": quyết định thư mục khi nhập
    return songs
end

----------------------------------------------------------------------
-- Ghi bài vào thư mục custom. Trùng tên thì thêm hậu tố (2), (3)... không ghi đè bài cũ.
-- trả về: số bài đã thêm   hoặc   nil, lý do
----------------------------------------------------------------------
function M.install(songs, dir)
    dir = dir or M.DIRS[songs.mode or "piano"]
    if type(writefile) ~= "function" or type(makefolder) ~= "function" or type(isfolder) ~= "function"
        or type(isfile) ~= "function" then
        return nil, "Executor has no file system support"
    end
    local ok, err = pcall(function()
        if not isfolder(dir) then makefolder(dir) end
    end)
    if not ok then return nil, tostring(err) end

    local catPath = dir .. "/_categories.txt"
    local catLines = {}
    if isfile(catPath) then
        for line in tostring(readfile(catPath)):gmatch("[^\r\n]+") do catLines[#catLines + 1] = line end
    end

    local added = 0
    for _, s in ipairs(songs) do
        local final, n = s.name, 1
        while isfile(dir .. "/" .. final .. ".txt") do
            n = n + 1
            final = s.name .. " (" .. n .. ")"
        end
        local head = {}
        local cats = s.cats or {}
        local custom = (#cats == 0) or (#cats == 1 and cats[1] == "custom")
        if not custom then head[#head + 1] = "--CAT:" .. table.concat(cats, ",") end
        head[#head + 1] = "--BPM:" .. tostring(s.bpm or "120")
        local okw = pcall(writefile, dir .. "/" .. final .. ".txt", table.concat(head, "\n") .. "\n" .. table.concat(s.sheet, "\n"))
        if okw then
            added = added + 1
            if not custom then catLines[#catLines + 1] = final .. "|" .. table.concat(cats, ",") end
        end
    end
    pcall(writefile, catPath, table.concat(catLines, "\n"))
    return added
end

-- Dùng khi chạy gói trực tiếp: đọc, kiểm tra rồi nhập
function M.run(text)
    local songs, err = M.parsePack(text)
    if not songs then
        notify("Error", "Invalid song pack: " .. tostring(err))
        return
    end
    local added, ierr = M.install(songs)
    if not added then
        notify("Error", tostring(ierr))
        return
    end
    notify("Success", "Imported " .. added .. " " .. TITLES[songs.mode or "piano"] .. "song(s)")
    if _G.AP_RefreshSongs then pcall(_G.AP_RefreshSongs) end
end

return M
