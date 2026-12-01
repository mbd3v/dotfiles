-- Library docs for kotlin-lsp in Android projects.
--
-- kotlin-lsp's Gradle import never attaches library sources to Android modules
-- (ExternalModuleDependencySetModuleBuilder.buildAll returns null for them in
-- 271.2085.0), so hover shows signatures without KDoc/Javadoc. The server can
-- also load a project from <root>/workspace.json. After a Gradle import, this
-- exports the imported model to that file, adds a SOURCES root to every library
-- (the SDK's sources/<platform> dir for android.jar, Gradle source jars for the
-- rest) and restarts the server on it. Edits to the Gradle build files make the
-- file stale, so the next start imports with Gradle again and regenerates it.
local M = {}

local init_script = vim.fn.stdpath("config") .. "/gradle/android-sources.init.gradle.kts"
local build_files = {
    "settings.gradle.kts", "settings.gradle", "build.gradle.kts", "build.gradle",
    "*/build.gradle.kts", "*/build.gradle", "gradle/libs.versions.toml", "gradle.properties",
}

local function is_android(root)
    return vim.fn.glob(root .. "/*/src/main/AndroidManifest.xml") ~= ""
end

local function mtime(path)
    local stat = vim.uv.fs_stat(path)
    return stat and stat.mtime.sec or 0
end

local function workspace_is_fresh(root)
    local generated = mtime(root .. "/workspace.json")
    if generated == 0 then
        return false
    end
    for _, pattern in ipairs(build_files) do
        for _, file in ipairs(vim.fn.glob(root .. "/" .. pattern, false, true)) do
            if mtime(file) > generated then
                return false
            end
        end
    end
    return true
end

local function regenerate(client)
    local root = client.root_dir
    local export_dir = vim.fn.tempname()
    vim.fn.mkdir(export_dir, "p")
    vim.notify("kotlin-lsp: adding library sources to workspace.json")
    client:request("workspace/executeCommand", { command = "exportWorkspace", arguments = { export_dir } }, function(err)
        if err then
            vim.notify("kotlin-lsp: exportWorkspace failed: " .. err.message, vim.log.levels.ERROR)
            return
        end
        local workspace = vim.json.decode(table.concat(vim.fn.readfile(export_dir .. "/workspace.json"), "\n"))
        vim.fn.delete(export_dir, "rf")

        -- The init script downloads the source jars of each Android module's debug
        -- compile classpath and lists them in <module>/build/nvim-source-jars.txt.
        vim.system(
            { root .. "/gradlew", "-q", "--no-configuration-cache", "-I", init_script, "nvimSourceJars" },
            { cwd = root, text = true },
            vim.schedule_wrap(function(res)
                if res.code ~= 0 then
                    vim.notify("kotlin-lsp: downloading library sources failed:\n" .. res.stderr, vim.log.levels.ERROR)
                    return
                end
                -- Keyed by group/artifact/version, the Gradle cache path segment that
                -- matches the "Gradle: group:artifact:version" library names.
                local source_jars = {}
                for _, list in ipairs(vim.fn.glob(root .. "/*/build/nvim-source-jars.txt", false, true)) do
                    for _, jar in ipairs(vim.fn.readfile(list)) do
                        local gav = jar:match("/files%-2%.1/([^/]+/[^/]+/[^/]+)/")
                        if gav and not jar:match("%-samples%-sources%.jar$") then
                            source_jars[gav] = jar
                        end
                    end
                end

                -- Exported paths use <HOME> and <WORKSPACE> placeholders that the
                -- importer expands. It accepts absolute paths too.
                for _, lib in ipairs(workspace.libraries) do
                    local source
                    for _, lib_root in ipairs(lib.roots) do
                        local platforms, platform = lib_root.path:match("^(.*)/platforms/([^/]+)/android%.jar$")
                        if platforms then
                            source = platforms .. "/sources/" .. platform
                            if not vim.uv.fs_stat((source:gsub("^<HOME>", vim.env.HOME))) then
                                vim.notify(("kotlin-lsp: no Android SDK sources for %s. Install them with the SDK manager: sources;%s")
                                    :format(platform, platform), vim.log.levels.WARN)
                                source = nil
                            end
                        end
                    end
                    local gav = lib.name:match("^Gradle: ([^:]+:[^:]+:[^:]+)$")
                    source = source or (gav and source_jars[gav:gsub(":", "/")])
                    if source then
                        table.insert(lib.roots, { path = source, type = "SOURCES" })
                    end
                end

                vim.fn.writefile({ vim.json.encode(workspace) }, root .. "/workspace.json")
                vim.cmd("lsp restart kotlin_lsp")
            end)
        )
    end)
end

function M.setup()
    vim.lsp.config("kotlin_lsp", {
        before_init = function(params, config)
            if config.root_dir and is_android(config.root_dir) and workspace_is_fresh(config.root_dir) then
                params.initializationOptions = vim.tbl_extend("force", params.initializationOptions or {}, {
                    buildTools = { [vim.uri_from_fname(config.root_dir)] = "json" },
                })
            end
        end,
    })

    -- `end` progress messages carry no title, so remember which token is the import.
    local import_tokens = {}
    vim.api.nvim_create_autocmd("LspProgress", {
        callback = function(ev)
            local client = vim.lsp.get_client_by_id(ev.data.client_id)
            if not client or client.name ~= "kotlin_lsp" then
                return
            end
            local token, value = ev.data.params.token, ev.data.params.value
            if value.kind == "begin" then
                import_tokens[token] = value.title == "Importing" or nil
            elseif value.kind == "end" and import_tokens[token] then
                import_tokens[token] = nil
                local root = client.root_dir
                if root and is_android(root) and not workspace_is_fresh(root) then
                    regenerate(client)
                end
            end
        end,
    })
end

return M
