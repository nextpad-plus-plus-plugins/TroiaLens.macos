// Painted-line range bookkeeping — port of the C# SyntaxColors.cs helpers
// Missing / Add / Truncate. Ranges are inclusive [first, last] line pairs,
// sorted and non-touching. Header-only so test/ranges_test.mm can hold it to
// the C# behaviour without linking the plugin.

#pragma once
#include <vector>
#include <utility>
#include <algorithm>

namespace tl {

using LineRange = std::pair<long, long>;   // inclusive [first, last]

/// Parts of first..last not in painted.
inline std::vector<LineRange> Missing(const std::vector<LineRange> &painted,
                                      long first, long last) {
    std::vector<LineRange> out;
    long at = first;
    for (const auto &[a, b] : painted) {
        if (b < at) continue;
        if (a > last) break;
        if (a > at) out.push_back({at, a - 1});
        at = b + 1;
        if (at > last) return out;
    }
    if (at <= last) out.push_back({at, last});
    return out;
}

inline void Add(std::vector<LineRange> &painted, long first, long last) {
    size_t i = 0;
    while (i < painted.size() && painted[i].second < first - 1) i++;
    while (i < painted.size() && painted[i].first <= last + 1) {
        first = std::min(first, painted[i].first);
        last = std::max(last, painted[i].second);
        painted.erase(painted.begin() + (long)i);
    }
    painted.insert(painted.begin() + (long)i, {first, last});
    // Jumping around a large document leaves islands; past a few, start over
    if (painted.size() > 64) {
        painted.clear();
        painted.push_back({first, last});
    }
}

/// Forgets line and everything after it: an edit there moved or changed those lines.
inline void Truncate(std::vector<LineRange> &painted, long line) {
    for (long i = (long)painted.size() - 1; i >= 0; i--) {
        if (painted[(size_t)i].first >= line)
            painted.erase(painted.begin() + i);
        else if (painted[(size_t)i].second >= line)
            painted[(size_t)i].second = line - 1;
    }
}

}  // namespace tl
