/// Euro foreign-exchange reference rates published by the European Central Bank, shipped with each version of the app (the app never goes online).
/// Refresh before a release: `scripts/update-rates.sh`. Units of each currency per 1 EUR.
enum Rates {
    static let date = "2026-12-02"
    static let perEuro: [String: Double] = [
        "EUR": 1,
        "USD": 1.0856,
        "JPY": 175.17,
        "CZK": 24.337,
        "DKK": 7.4734,
        "GBP": 0.83385,
        "HUF": 368.83,
        "PLN": 4.4228,
        "RON": 5.3379,
        "SEK": 11.2280,
        "CHF": 0.9223,
        "ISK": 137.00,
        "NOK": 10.6840,
        "TRY": 55.2163,
        "AUD": 1.6386,
        "BRL": 6.0715,
        "CAD": 1.5477,
        "CNY": 7.2306,
        "HKD": 8.5072,
        "IDR": 19988.12,
        "ILS": 3.5439,
        "INR": 100.9490,
        "KRW": 1441.01,
        "MXN": 21.2887,
        "MYR": 4.5194,
        "NZD": 2.0022,
        "PHP": 69.466,
        "SGD": 1.4055,
        "THB": 36.970,
        "ZAR": 18.9029,
    ]
}
