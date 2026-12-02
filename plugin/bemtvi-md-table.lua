-- Auto-loaded when the plugin is on the runtimepath (sourced from `plugin/`). Table
-- alignment needs no configuration — registering the decoration provider is the whole
-- setup — so this turns it on out of the box.
--
-- `setup()` is a full reconfigure, so a user calling
-- `require("bemtvi-md-table").setup({...})` from their init.lua just re-applies it.
-- To switch it off set the option `btv.o["md_table.enabled"] = false` (everywhere;
-- `btv.wso` for one workspace), or `:MdTableToggle` (this buffer). See
-- `:help bemtvi-md-table`.
require("bemtvi-md-table").setup({})
