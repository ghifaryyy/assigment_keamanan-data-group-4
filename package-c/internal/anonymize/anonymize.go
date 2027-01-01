// Package anonymize turns raw participants into a k-anonymous, l-diverse release.
package anonymize

import (
	"fmt"
	"math"
	"sort"
	"strings"

	"onprem_release/internal/model"
	"onprem_release/internal/policy"
)

// Released is one row of the public release. PROVIDED.
// There is NO name and NO phone: direct identifiers never leave the server.
type Released struct {
	AgeRange        string `json:"age_range"`
	Gender          string `json:"gender"`
	PostalPrefix    string `json:"postal_prefix"`
	OccupationGroup string `json:"occupation_group"`
	HealthCondition string `json:"health_condition"`
}

// Report tells the reviewer what the release achieved. PROVIDED.
type Report struct {
	KTarget          int     `json:"k_target"`
	LTarget          int     `json:"l_target"`
	KAchieved        int     `json:"k_achieved"`
	LAchieved        int     `json:"l_achieved"`
	RowsIn           int     `json:"rows_in"`
	RowsOut          int     `json:"rows_out"`
	GroupsKept       int     `json:"groups_kept"`
	GroupsSuppressed int     `json:"groups_suppressed"`
	SuppressedPct    float64 `json:"suppressed_pct"`
}

// TASK R1 — generalize an age into a band of the given width, aligned at 0.
//
//	AgeRange(34, 10) = "30-39"      AgeRange(34, 20) = "20-39"      AgeRange(0, 10) = "0-9"
func AgeRange(age, width int) string {
	if width <= 0 {
		return ""
	}
	start := age / width * width
	if age < 0 && age%width != 0 {
		start -= width
	}
	return fmt.Sprintf("%d-%d", start, start+width-1)
}

// TASK R2 — keep the first n characters of a postal code and mask the rest with "*".
//
//	PostalPrefix("40257", 3) = "402**"     PostalPrefix("40257", 0) = "*****"
//
// A code that is not longer than n is returned unchanged ("402", 3 -> "402").
func PostalPrefix(code string, n int) string {
	if n <= 0 {
		return strings.Repeat("*", len(code))
	}
	if n >= len(code) {
		return code
	}
	return code[:n] + strings.Repeat("*", len(code)-n)
}

// TASK R3 — map an occupation to its group using the policy map;
// an occupation that is not in the map becomes "other".
func OccupationGroup(occupation string, groups map[string]string) string {
	if group, ok := groups[occupation]; ok {
		return group
	}
	return "other"
}

// TASK R4 — build the release.
//
//  1. Generalize every participant into a Released row using rp.AgeBandWidth,
//     rp.PostalPrefixLen and rp.OccupationGroups (gender and health condition are kept).
//  2. Group the rows that share the same generalized quasi-identifiers
//     (age range, gender, postal prefix, occupation group). The health condition
//     is NOT part of the group key: it is the sensitive attribute.
//  3. Keep a group only if it has at least k rows (k-anonymity) AND at least l
//     DISTINCT health conditions (l-diversity). Otherwise suppress (drop) the whole group.
//  4. Return the kept rows and a Report:
//     KAchieved = size of the smallest kept group, LAchieved = fewest distinct conditions in a kept group,
//     RowsIn / RowsOut, GroupsKept / GroupsSuppressed,
//     SuppressedPct = (RowsIn-RowsOut)/RowsIn*100 rounded to 1 decimal (0 when RowsIn is 0).
//  5. The returned slice is never nil (use []Released{}), and sorted so the result is the same every time.
//
// Hints: a map whose key is a struct, len(), sort.Slice, math.Round.
// Run `go test ./internal/anonymize` until every test passes.
func Anonymize(rows []model.Participant, rp policy.ReleasePolicy, k, l int) ([]Released, Report) {
	out := []Released{}
	report := Report{
		KTarget: k,
		LTarget: l,
		RowsIn:  len(rows),
	}

	type groupKey struct {
		AgeRange        string
		Gender          string
		PostalPrefix    string
		OccupationGroup string
	}
	type groupData struct {
		rows       []Released
		conditions map[string]struct{}
	}

	groups := make(map[groupKey]*groupData)
	for _, row := range rows {
		released := Released{
			AgeRange:        AgeRange(row.Age, rp.AgeBandWidth),
			Gender:          row.Gender,
			PostalPrefix:    PostalPrefix(row.PostalCode, rp.PostalPrefixLen),
			OccupationGroup: OccupationGroup(row.Occupation, rp.OccupationGroups),
			HealthCondition: row.HealthCondition,
		}
		key := groupKey{
			AgeRange:        released.AgeRange,
			Gender:          released.Gender,
			PostalPrefix:    released.PostalPrefix,
			OccupationGroup: released.OccupationGroup,
		}
		group := groups[key]
		if group == nil {
			group = &groupData{rows: []Released{}, conditions: make(map[string]struct{})}
			groups[key] = group
		}
		group.rows = append(group.rows, released)
		group.conditions[row.HealthCondition] = struct{}{}
	}

	kAchieved := 0
	lAchieved := 0
	for _, group := range groups {
		if len(group.rows) < k || len(group.conditions) < l {
			report.GroupsSuppressed++
			continue
		}
		report.GroupsKept++
		if kAchieved == 0 || len(group.rows) < kAchieved {
			kAchieved = len(group.rows)
		}
		distinct := len(group.conditions)
		if lAchieved == 0 || distinct < lAchieved {
			lAchieved = distinct
		}
		out = append(out, group.rows...)
	}

	sort.Slice(out, func(i, j int) bool {
		a, b := out[i], out[j]
		if a.AgeRange != b.AgeRange {
			return a.AgeRange < b.AgeRange
		}
		if a.Gender != b.Gender {
			return a.Gender < b.Gender
		}
		if a.PostalPrefix != b.PostalPrefix {
			return a.PostalPrefix < b.PostalPrefix
		}
		if a.OccupationGroup != b.OccupationGroup {
			return a.OccupationGroup < b.OccupationGroup
		}
		return a.HealthCondition < b.HealthCondition
	})

	report.KAchieved = kAchieved
	report.LAchieved = lAchieved
	report.RowsOut = len(out)
	if report.RowsIn > 0 {
		report.SuppressedPct = math.Round(float64(report.RowsIn-report.RowsOut)/float64(report.RowsIn)*1000) / 10
	}
	return out, report
}
