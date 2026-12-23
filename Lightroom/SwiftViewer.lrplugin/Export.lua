local LrApplication = import "LrApplication"
local LrDialogs = import "LrDialogs"
local LrFileUtils = import "LrFileUtils"
local LrPathUtils = import "LrPathUtils"
local LrProgressScope = import "LrProgressScope"
local LrTasks = import "LrTasks"

local function jsonString(value)
    if not value then return "null" end
    return '"' .. value:gsub('[%z\1-\31\\"]', function(character)
        if character == '"' or character == '\\' then return '\\' .. character end
        return string.format("\\u%04x", string.byte(character))
    end) .. '"'
end

local function exportCatalog(file, catalog, progress)
    local function write(...)
        assert(file:write(...))
    end
    local photos = catalog:getAllPhotos()
    local colors = { red = "Red", yellow = "Yellow", green = "Green", blue = "Blue", purple = "Purple" }
    local paths = {}
    local photoCount = 0
    local catalogPath = catalog:getPath()
    local name = LrPathUtils.removeExtension(LrPathUtils.leafName(catalogPath))
    write('{"version":1,"name":', jsonString(name), ',"catalogPath":', jsonString(catalogPath), ',"photos":[')

    for start = 1, #photos, 500 do
        if progress:isCanceled() then return false end
        local chunk = {}
        for i = start, math.min(start + 499, #photos) do
            chunk[#chunk + 1] = photos[i]
        end
        local rows = catalog:batchGetRawMetadata(chunk, {
            "path", "rating", "colorNameForLabel", "label", "pickStatus", "isVirtualCopy"
        })
        for _, photo in ipairs(chunk) do
            local row = rows[photo]
            -- 仮想コピーの path は元の写真のファイル。写真の一覧には元の写真だけを書き、コレクションの
            -- メンバーは元のファイルにまとめる（仮想コピーだけを入れたコレクションから写真が消えないように）。
            if row and row.path and row.path ~= "" and row.isVirtualCopy then
                paths[photo] = row.path
            elseif row and row.path and row.path ~= "" then
                local label = colors[row.colorNameForLabel]
                if not label and row.label and row.label ~= "" then
                    label = row.label
                end
                paths[photo] = row.path
                if photoCount > 0 then write(',') end
                write('{"path":', jsonString(row.path), ',"rating":', tostring(row.rating or 0),
                    ',"label":', jsonString(label), ',"flag":', tostring(row.pickStatus or 0),
                    ',"imageID":', tostring(photo.localIdentifier or "null"), '}')
                photoCount = photoCount + 1
            end
        end
        progress:setPortionComplete(math.min(start + 499, #photos), math.max(#photos, 1))
        LrTasks.yield()
    end

    write('],"collections":[')
    local groupCount = 0
    local function writeCollections(parent, prefix)
        for _, group in ipairs(parent:getChildCollections()) do
            if progress:isCanceled() then return false end
            if not group:isSmartCollection() then
                if groupCount > 0 then write(',') end
                write('{"name":', jsonString(prefix .. group:getName()), ',"paths":[')
                local hasMember = false
                local written = {}
                for _, photo in ipairs(group:getPhotos()) do
                    local path = paths[photo]
                    if path and not written[path] then
                        written[path] = true
                        if hasMember then write(',') end
                        write(jsonString(path))
                        hasMember = true
                    end
                end
                write(']}')
                groupCount = groupCount + 1
            end
        end
        for _, set in ipairs(parent:getChildCollectionSets()) do
            if not writeCollections(set, prefix .. set:getName() .. " / ") then return false end
        end
        return not progress:isCanceled()
    end

    if not writeCollections(catalog, "") then return false end
    write(']}\n')
    return true
end

LrTasks.startAsyncTask(function()
    local destination = LrDialogs.runSavePanel {
        title = "SwiftViewer 用カタログを書き出す",
        requiredFileType = "json",
        canCreateDirectories = true,
    }
    if not destination then return end

    local finalPath = LrFileUtils.chooseUniqueFileName(destination)
    local temporary = LrFileUtils.chooseUniqueFileName(finalPath .. ".swiftviewer.tmp")
    local file, message = io.open(temporary, "wb")
    if not file then
        LrDialogs.showError(message)
        return
    end
    local progress = LrProgressScope { title = "カタログを書き出し中" }
    local ok, result = LrTasks.pcall(exportCatalog, file, LrApplication.activeCatalog(), progress)
    local closed, closeError = file:close()
    progress:done()
    if ok and result and closed then
        local moved, moveError = LrFileUtils.move(temporary, finalPath)
        if moved then
            LrDialogs.message("SwiftViewer 用カタログを書き出しました", finalPath, "info")
            return
        end
        message = moveError
    elseif not ok then
        message = result
    elseif not closed then
        message = closeError
    end
    LrFileUtils.delete(temporary)
    if message then LrDialogs.showError(tostring(message)) end
end)
