const lang = @import("language");

pub const i18n = switch (lang.lang) {
    .@"en-us" => struct {
        pub const cli = @import("i18n/en-us/cli.zon");
    },
    .@"zh-cn" => struct {
        pub const cli = @import("i18n/zh-cn/cli.zon");
    },
};
