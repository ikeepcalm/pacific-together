// Lightweight localization loader for the Pacific Together installer.
// All locale tables live under app/i18n/<locale>.cs, one partial-class file per language (en.cs is the base/fallback).
// To add a new language: create app/i18n/<code>.cs returning a Dictionary<string, string> and append an entry to Locales below.
using System;
using System.Collections.Generic;
using System.Globalization;

static partial class Loc
{
    sealed class LocaleEntry
    {
        public readonly string Code;
        public readonly string Label;
        public readonly string[] Prefixes;
        public readonly Func<Dictionary<string, string>> Loader;

        public LocaleEntry(string code, string label, string[] prefixes, Func<Dictionary<string, string>> loader)
        {
            Code = code;
            Label = label;
            Prefixes = prefixes;
            Loader = loader;
        }
    }

    static readonly LocaleEntry[] Locales =
    {
        new LocaleEntry("en", "English", new[] { "en" }, BuildEn),
        new LocaleEntry("ru", "Русский", new[] { "ru" }, BuildRu),
        new LocaleEntry("zh", "简体中文", new[] { "zh" }, BuildZh)
    };

    public static readonly string[] SupportedLanguages = BuildSupportedLanguages();

    static readonly Dictionary<string, Dictionary<string, string>> Cache =
        new Dictionary<string, Dictionary<string, string>>(StringComparer.OrdinalIgnoreCase);

    static string lang = "en";

    public static string Lang
    {
        get { return lang; }
        set { lang = Normalize(value) ?? "en"; }
    }

    static string[] BuildSupportedLanguages()
    {
        var arr = new string[Locales.Length];
        for (int i = 0; i < Locales.Length; i++) arr[i] = Locales[i].Code;
        return arr;
    }

    static LocaleEntry FindLocale(string code)
    {
        if (string.IsNullOrWhiteSpace(code)) return null;
        string s = code.Trim().ToLowerInvariant();
        foreach (var entry in Locales)
        {
            if (entry.Code.Equals(s, StringComparison.OrdinalIgnoreCase)) return entry;
            foreach (var prefix in entry.Prefixes)
                if (s.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return entry;
        }
        return null;
    }

    public static string Normalize(string code)
    {
        var entry = FindLocale(code);
        return entry != null ? entry.Code : null;
    }

    public static string SystemDefault()
    {
        try
        {
            string n = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName.ToLowerInvariant();
            string norm = Normalize(n);
            if (norm != null) return norm;
        }
        catch { }
        return "en";
    }

    public static string DisplayName(string code)
    {
        var entry = FindLocale(code);
        return entry != null ? entry.Label : (code ?? "").ToUpperInvariant();
    }

    public static Dictionary<string, string> GetTable(string code)
    {
        var entry = FindLocale(code);
        if (entry == null) return null;
        Dictionary<string, string> table;
        if (!Cache.TryGetValue(entry.Code, out table))
        {
            table = (entry.Loader != null ? entry.Loader() : null) ?? new Dictionary<string, string>();
            Cache[entry.Code] = table;
        }
        return table;
    }

    public static string T(string key)
    {
        if (string.IsNullOrEmpty(key)) return "";
        string value;
        var table = GetTable(lang);
        if (table != null && table.TryGetValue(key, out value) && value != null) return value;
        if (!lang.Equals("en", StringComparison.OrdinalIgnoreCase))
        {
            var fallback = GetTable("en");
            if (fallback != null && fallback.TryGetValue(key, out value) && value != null) return value;
        }
        return key;
    }

    public static string F(string key, params object[] args)
    {
        string fmt = T(key);
        try { return string.Format(CultureInfo.InvariantCulture, fmt, args); }
        catch (FormatException) { return fmt; }
    }
}
