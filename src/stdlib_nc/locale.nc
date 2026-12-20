// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// locale.nc - Internationalization (i18n) utilities
// Provides locale-aware formatting and string handling

module locale;

// Current locale settings
let current_locale: string = "en_US";
let current_language: string = "en";
let current_territory: string = "US";
let current_encoding: string = "UTF-8";
let decimal_point: string = ".";
let thousands_sep: string = ",";
let currency_symbol: string = "$";
let currency_decimal: string = ".";
let currency_thousands: string = ",";
let date_format: string = "%m/%d/%Y";
let time_format: string = "%H:%M:%S";
let datetime_format: string = "%m/%d/%Y %H:%M:%S";
let am_pm: list<string> = ["AM", "PM"];
let first_weekday: int = 1;  // 1 = Monday, 7 = Sunday
let month_names: list<string> = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
let month_names_short: list<string> = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
let weekday_names: list<string> = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"];
let weekday_names_short: list<string> = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];

// Locale presets
let locale_data: map<string, map<string, any> > = {
    "en_US": {
        "language": "en",
        "territory": "US",
        "decimal_point": ".",
        "thousands_sep": ",",
        "currency_symbol": "$",
        "currency_decimal": ".",
        "currency_thousands": ",",
        "date_format": "%m/%d/%Y",
        "time_format": "%I:%M:%S %p",
        "datetime_format": "%m/%d/%Y %I:%M:%S %p",
        "am_pm": ["AM", "PM"],
        "first_weekday": 7,
        "months": ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"],
        "months_short": ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"],
        "weekdays": ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"],
        "weekdays_short": ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"],
    },
    "en_GB": {
        "language": "en",
        "territory": "GB",
        "decimal_point": ".",
        "thousands_sep": ",",
        "currency_symbol": "£",
        "currency_decimal": ".",
        "currency_thousands": ",",
        "date_format": "%d/%m/%Y",
        "time_format": "%H:%M:%S",
        "datetime_format": "%d/%m/%Y %H:%M:%S",
        "am_pm": ["am", "pm"],
        "first_weekday": 1,
        "months": ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"],
        "months_short": ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"],
        "weekdays": ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"],
        "weekdays_short": ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"],
    },
    "nl_NL": {
        "language": "nl",
        "territory": "NL",
        "decimal_point": ",",
        "thousands_sep": ".",
        "currency_symbol": "€",
        "currency_decimal": ",",
        "currency_thousands": ".",
        "date_format": "%d-%m-%Y",
        "time_format": "%H:%M:%S",
        "datetime_format": "%d-%m-%Y %H:%M:%S",
        "am_pm": ["", ""],
        "first_weekday": 1,
        "months": ["januari", "februari", "maart", "april", "mei", "juni", "juli", "augustus", "september", "oktober", "november", "december"],
        "months_short": ["jan", "feb", "mrt", "apr", "mei", "jun", "jul", "aug", "sep", "okt", "nov", "dec"],
        "weekdays": ["maandag", "dinsdag", "woensdag", "donderdag", "vrijdag", "zaterdag", "zondag"],
        "weekdays_short": ["ma", "di", "wo", "do", "vr", "za", "zo"],
    },
    "de_DE": {
        "language": "de",
        "territory": "DE",
        "decimal_point": ",",
        "thousands_sep": ".",
        "currency_symbol": "€",
        "currency_decimal": ",",
        "currency_thousands": ".",
        "date_format": "%d.%m.%Y",
        "time_format": "%H:%M:%S",
        "datetime_format": "%d.%m.%Y %H:%M:%S",
        "am_pm": ["", ""],
        "first_weekday": 1,
        "months": ["Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August", "September", "Oktober", "November", "Dezember"],
        "months_short": ["Jan", "Feb", "Mär", "Apr", "Mai", "Jun", "Jul", "Aug", "Sep", "Okt", "Nov", "Dez"],
        "weekdays": ["Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag", "Sonntag"],
        "weekdays_short": ["Mo", "Di", "Mi", "Do", "Fr", "Sa", "So"],
    },
    "fr_FR": {
        "language": "fr",
        "territory": "FR",
        "decimal_point": ",",
        "thousands_sep": " ",
        "currency_symbol": "€",
        "currency_decimal": ",",
        "currency_thousands": " ",
        "date_format": "%d/%m/%Y",
        "time_format": "%H:%M:%S",
        "datetime_format": "%d/%m/%Y %H:%M:%S",
        "am_pm": ["", ""],
        "first_weekday": 1,
        "months": ["janvier", "février", "mars", "avril", "mai", "juin", "juillet", "août", "septembre", "octobre", "novembre", "décembre"],
        "months_short": ["janv.", "févr.", "mars", "avril", "mai", "juin", "juil.", "août", "sept.", "oct.", "nov.", "déc."],
        "weekdays": ["lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche"],
        "weekdays_short": ["lun.", "mar.", "mer.", "jeu.", "ven.", "sam.", "dim."],
    },
    "es_ES": {
        "language": "es",
        "territory": "ES",
        "decimal_point": ",",
        "thousands_sep": ".",
        "currency_symbol": "€",
        "currency_decimal": ",",
        "currency_thousands": ".",
        "date_format": "%d/%m/%Y",
        "time_format": "%H:%M:%S",
        "datetime_format": "%d/%m/%Y %H:%M:%S",
        "am_pm": ["", ""],
        "first_weekday": 1,
        "months": ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"],
        "months_short": ["ene", "feb", "mar", "abr", "may", "jun", "jul", "ago", "sep", "oct", "nov", "dic"],
        "weekdays": ["lunes", "martes", "miércoles", "jueves", "viernes", "sábado", "domingo"],
        "weekdays_short": ["lun", "mar", "mié", "jue", "vie", "sáb", "dom"],
    },
    "it_IT": {
        "language": "it",
        "territory": "IT",
        "decimal_point": ",",
        "thousands_sep": ".",
        "currency_symbol": "€",
        "currency_decimal": ",",
        "currency_thousands": ".",
        "date_format": "%d/%m/%Y",
        "time_format": "%H:%M:%S",
        "datetime_format": "%d/%m/%Y %H:%M:%S",
        "am_pm": ["", ""],
        "first_weekday": 1,
        "months": ["gennaio", "febbraio", "marzo", "aprile", "maggio", "giugno", "luglio", "agosto", "settembre", "ottobre", "novembre", "dicembre"],
        "months_short": ["gen", "feb", "mar", "apr", "mag", "giu", "lug", "ago", "set", "ott", "nov", "dic"],
        "weekdays": ["lunedì", "martedì", "mercoledì", "giovedì", "venerdì", "sabato", "domenica"],
        "weekdays_short": ["lun", "mar", "mer", "gio", "ven", "sab", "dom"],
    },
    "ja_JP": {
        "language": "ja",
        "territory": "JP",
        "decimal_point": ".",
        "thousands_sep": ",",
        "currency_symbol": "¥",
        "currency_decimal": ".",
        "currency_thousands": ",",
        "date_format": "%Y年%m月%d日",
        "time_format": "%H時%M分%S秒",
        "datetime_format": "%Y年%m月%d日 %H時%M分%S秒",
        "am_pm": ["午前", "午後"],
        "first_weekday": 7,
        "months": ["1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月", "9月", "10月", "11月", "12月"],
        "months_short": ["1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月", "9月", "10月", "11月", "12月"],
        "weekdays": ["月曜日", "火曜日", "水曜日", "木曜日", "金曜日", "土曜日", "日曜日"],
        "weekdays_short": ["月", "火", "水", "木", "金", "土", "日"],
    },
    "zh_CN": {
        "language": "zh",
        "territory": "CN",
        "decimal_point": ".",
        "thousands_sep": ",",
        "currency_symbol": "¥",
        "currency_decimal": ".",
        "currency_thousands": ",",
        "date_format": "%Y年%m月%d日",
        "time_format": "%H:%M:%S",
        "datetime_format": "%Y年%m月%d日 %H:%M:%S",
        "am_pm": ["上午", "下午"],
        "first_weekday": 1,
        "months": ["一月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "十一月", "十二月"],
        "months_short": ["1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月", "9月", "10月", "11月", "12月"],
        "weekdays": ["星期一", "星期二", "星期三", "星期四", "星期五", "星期六", "星期日"],
        "weekdays_short": ["周一", "周二", "周三", "周四", "周五", "周六", "周日"],
    },
    "ko_KR": {
        "language": "ko",
        "territory": "KR",
        "decimal_point": ".",
        "thousands_sep": ",",
        "currency_symbol": "₩",
        "currency_decimal": ".",
        "currency_thousands": ",",
        "date_format": "%Y년 %m월 %d일",
        "time_format": "%H시 %M분 %S초",
        "datetime_format": "%Y년 %m월 %d일 %H시 %M분 %S초",
        "am_pm": ["오전", "오후"],
        "first_weekday": 7,
        "months": ["1월", "2월", "3월", "4월", "5월", "6월", "7월", "8월", "9월", "10월", "11월", "12월"],
        "months_short": ["1월", "2월", "3월", "4월", "5월", "6월", "7월", "8월", "9월", "10월", "11월", "12월"],
        "weekdays": ["월요일", "화요일", "수요일", "목요일", "금요일", "토요일", "일요일"],
        "weekdays_short": ["월", "화", "수", "목", "금", "토", "일"],
    },
    "pt_BR": {
        "language": "pt",
        "territory": "BR",
        "decimal_point": ",",
        "thousands_sep": ".",
        "currency_symbol": "R$",
        "currency_decimal": ",",
        "currency_thousands": ".",
        "date_format": "%d/%m/%Y",
        "time_format": "%H:%M:%S",
        "datetime_format": "%d/%m/%Y %H:%M:%S",
        "am_pm": ["", ""],
        "first_weekday": 7,
        "months": ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro"],
        "months_short": ["jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez"],
        "weekdays": ["segunda-feira", "terça-feira", "quarta-feira", "quinta-feira", "sexta-feira", "sábado", "domingo"],
        "weekdays_short": ["seg", "ter", "qua", "qui", "sex", "sáb", "dom"],
    },
    "ru_RU": {
        "language": "ru",
        "territory": "RU",
        "decimal_point": ",",
        "thousands_sep": " ",
        "currency_symbol": "₽",
        "currency_decimal": ",",
        "currency_thousands": " ",
        "date_format": "%d.%m.%Y",
        "time_format": "%H:%M:%S",
        "datetime_format": "%d.%m.%Y %H:%M:%S",
        "am_pm": ["", ""],
        "first_weekday": 1,
        "months": ["января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября", "ноября", "декабря"],
        "months_short": ["янв", "фев", "мар", "апр", "май", "июн", "июл", "авг", "сен", "окт", "ноя", "дек"],
        "weekdays": ["понедельник", "вторник", "среда", "четверг", "пятница", "суббота", "воскресенье"],
        "weekdays_short": ["пн", "вт", "ср", "чт", "пт", "сб", "вс"],
    },
};

// Set the current locale
pub fn setlocale(locale: string): bool {
    if !locale_data.has(locale) {
        // Try with just language
        let parts = locale.split("_");
        if parts.len() >= 1 {
            for key in locale_data.keys() {
                if key.starts_with(parts[0]) {
                    locale = key;
                    break;
                }
            }
        }
        if !locale_data.has(locale) {
            return false;
        }
    }
    
    let data = locale_data[locale];
    current_locale = locale;
    current_language = data["language"] as string;
    current_territory = data["territory"] as string;
    decimal_point = data["decimal_point"] as string;
    thousands_sep = data["thousands_sep"] as string;
    currency_symbol = data["currency_symbol"] as string;
    currency_decimal = data["currency_decimal"] as string;
    currency_thousands = data["currency_thousands"] as string;
    date_format = data["date_format"] as string;
    time_format = data["time_format"] as string;
    datetime_format = data["datetime_format"] as string;
    am_pm = data["am_pm"] as list<string>;
    first_weekday = data["first_weekday"] as int;
    month_names = data["months"] as list<string>;
    month_names_short = data["months_short"] as list<string>;
    weekday_names = data["weekdays"] as list<string>;
    weekday_names_short = data["weekdays_short"] as list<string>;
    
    return true;
}

// Get current locale
pub fn getlocale(): string {
    return current_locale;
}

// Get language code
pub fn get_language(): string {
    return current_language;
}

// Get territory/country code
pub fn get_territory(): string {
    return current_territory;
}

// Get list of available locales
pub fn available_locales(): list<string> {
    return locale_data.keys();
}

// Format a number with locale-specific separators
pub fn format_number(n: float, decimals: int = 2): string {
    let s = n.to_fixed(decimals);
    let parts = s.split(".");
    let int_part = parts[0];
    let dec_part = "";
    if parts.len() > 1 {
        dec_part = parts[1];
    }
    
    // Add thousands separators
    let result = "";
    let len = int_part.len();
    let negative = int_part.starts_with("-");
    if negative {
        int_part = int_part.slice(1);
        len -= 1;
    }
    
    for i in 0..len {
        if i > 0 and (len - i) % 3 == 0 {
            result += thousands_sep;
        }
        result += int_part.chars()[i];
    }
    
    if negative {
        result = "-" + result;
    }
    
    if decimals > 0 {
        result += decimal_point + dec_part;
    }
    
    return result;
}

// Parse a locale-formatted number
pub fn parse_number(s: string): float {
    // Remove thousands separator
    let cleaned = s.replace(thousands_sep, "");
    // Replace decimal point with standard dot
    if decimal_point != "." {
        cleaned = cleaned.replace(decimal_point, ".");
    }
    return cleaned.to_float();
}

// Format currency with locale settings
pub fn format_currency(amount: float, symbol_position: string = "before"): string {
    let s = "";
    let abs_amount: float = amount;
    if abs_amount < 0.0 {
        abs_amount = 0.0 - abs_amount;
    }
    
    // Format the number part
    let num_str = "";
    let int_part = abs_amount.to_int();
    let dec_part = ((abs_amount - int_part) * 100).round().to_int();
    
    // Add thousands separators to integer part
    let int_str = int_part.to_string();
    let len = int_str.len();
    for i in 0..len {
        if i > 0 and (len - i) % 3 == 0 {
            num_str += currency_thousands;
        }
        num_str += int_str.chars()[i];
    }
    
    // Add decimal part
    if dec_part > 0 {
        num_str += currency_decimal;
        if dec_part < 10 {
            num_str += "0";
        }
        num_str += dec_part.to_string();
    }
    
    // Add currency symbol
    if amount < 0 {
        if symbol_position == "before" {
            s = "-" + currency_symbol + num_str;
        } else {
            s = "-" + num_str + " " + currency_symbol;
        }
    } else {
        if symbol_position == "before" {
            s = currency_symbol + num_str;
        } else {
            s = num_str + " " + currency_symbol;
        }
    }
    
    return s;
}

// Get month name
pub fn month_name(month: int, short: bool = false): string {
    if month < 1 or month > 12 {
        return "";
    }
    if short {
        return month_names_short[month - 1];
    }
    return month_names[month - 1];
}

// Get weekday name (1 = Monday in ISO, but respects locale first_weekday)
pub fn weekday_name(weekday: int, short: bool = false): string {
    if weekday < 0 or weekday > 6 {
        return "";
    }
    if short {
        return weekday_names_short[weekday];
    }
    return weekday_names[weekday];
}

// Get AM/PM marker
pub fn am_pm_marker(is_pm: bool): string {
    if is_pm {
        return am_pm[1];
    }
    return am_pm[0];
}

// Get decimal point character
pub fn get_decimal_point(): string {
    return decimal_point;
}

// Get thousands separator
pub fn get_thousands_sep(): string {
    return thousands_sep;
}

// Get currency symbol
pub fn get_currency_symbol(): string {
    return currency_symbol;
}

// Get date format string
pub fn get_date_format(): string {
    return date_format;
}

// Get time format string
pub fn get_time_format(): string {
    return time_format;
}

// Get first day of week (1 = Monday, 7 = Sunday)
pub fn get_first_weekday(): int {
    return first_weekday;
}

// Translate a string (simple key-value translation)
// For more complex i18n, use a dedicated translation system
let translations: map<string, map<string, string> > = {};

pub fn load_translations(locale: string, trans: map<string, string>): void {
    translations[locale] = trans;
}

pub fn translate(key: string, fallback: string = ""): string {
    if translations.has(current_locale) {
        let trans = translations[current_locale];
        if trans.has(key) {
            return trans[key];
        }
    }
    // Fallback to English
    if translations.has("en_US") {
        let trans = translations["en_US"];
        if trans.has(key) {
            return trans[key];
        }
    }
    let dl: int = fallback.len();
    if dl > 0 {
        return fallback;
    }
    return key;
}

// Alias for translate
pub fn t(key: string, fallback: string = ""): string {
    return translate(key, fallback);
}

// Plural forms handling
pub fn translate_plural(key_singular: string, key_plural: string, count: int, default_singular: string = "", default_plural: string = ""): string {
    let key = "";
    if count == 1 {
        key = key_singular;
    } else {
        key = key_plural;
    }
    let default_str = "";
    if count == 1 {
        default_str = default_singular;
    } else {
        default_str = default_plural;
    }
    return translate(key, default_str);
}

// Alias for translate_plural
pub fn tn(key_singular: string, key_plural: string, count: int, default_singular: string = "", default_plural: string = ""): string {
    return translate_plural(key_singular, key_plural, count, default_singular, default_plural);
}

// Collation / string comparison with locale awareness
pub fn compare(a: string, b: string): int {
    // Basic comparison - for proper collation, use ICU or similar
    let a_lower = a.to_lower();
    let b_lower = b.to_lower();
    
    if a_lower < b_lower {
        return -1;
    }
    if a_lower > b_lower {
        return 1;
    }
    return 0;
}

// Case-insensitive comparison
pub fn compare_ignore_case(a: string, b: string): int {
    return compare(a, b);
}

// Check if string sorts before another
pub fn strcoll_lt(a: string, b: string): bool {
    return compare(a, b) < 0;
}

// Check if strings are equal (case-insensitive, locale-aware)
pub fn strcoll_eq(a: string, b: string): bool {
    return compare(a, b) == 0;
}

// Convert string to normalized form for comparison
pub fn strxfrm(s: string): string {
    // Basic normalization: lowercase and remove diacritics would go here
    return s.to_lower();
}

// Encoding utilities
pub fn get_encoding(): string {
    return current_encoding;
}

pub fn set_encoding(enc: string): void {
    current_encoding = enc;
}

// Check if current locale uses 24-hour format
pub fn uses_24hour(): bool {
    return time_format.contains("%H") and !time_format.contains("%I");
}

// Get locale-specific text direction
pub fn text_direction(): string {
    // RTL languages
    let rtl_langs = ["ar", "he", "fa", "ur", "yi"];
    if rtl_langs.contains(current_language) {
        return "rtl";
    }
    return "ltr";
}
