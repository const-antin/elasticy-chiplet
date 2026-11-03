module ErrorUtil(internalError) where
internalError :: String -> a
internalError = error
