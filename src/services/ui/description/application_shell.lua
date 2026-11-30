-- Declarative application frame. No executable callbacks or client permissions.
return {
    schema = 'devicecode.ui.application-shell/2',
    id = 'jangala.product-shell',
    header = {
        identity = 'product-identity',
        -- Header action order is the authoritative visual and keyboard order.
        actions = { 'language-entry', 'notification-entry', 'account-entry' },
    },
    main = { landmark = 'main', scroll = 'independent', skip_link = true },
    -- Entry is a single scrollable document; not a miniature authenticated app.
    -- These are workshop compositions, NOT a substitute for server-side ingress
    -- classification or an authenticated Principal's Grants.
    entry = {
        navigation = 'none',
        layout = 'single-scroll',
        sign_in_behavior = 'focused-view',
        header = {
            without_sign_in = { 'language-entry' },
            with_sign_in = { 'language-entry', 'sign-in-entry' },
        },
        examples = {
            ['information-and-sign-in'] = {
                sign_in = true,
                information = { 'network-information', 'help' },
            },
            ['information-only'] = {
                sign_in = false,
                information = { 'network-information', 'help' },
            },
            ['sign-in-only'] = { sign_in = true, information = {} },
            minimal = { sign_in = false, information = {} },
        },
    },
    navigation = 'jangala.primary',
    composition = {
        narrow = 'header-main-bottom-navigation',
        wide = 'header-sidebar-main',
        monitoring = 'main-only',
    },
    breakpoint_px = 940,
}
