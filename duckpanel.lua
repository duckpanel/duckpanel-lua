-- Bob follows literal requires, including wire's lazy lookup of SDK metadata.
-- The Defold entry point already imports this module's implementation directly.
local implementation = "duckpanel.init"
return require(implementation)
