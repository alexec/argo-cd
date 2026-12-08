// Package progsync has a copy of the maxUpdate logic of
// UpdateApplicationSetApplicationStatusProgress in
// applicationset/progressivesync/progressive_sync.go:843-876
// (argo-cd commit 59b359e41). Changes are marked "MODEL:".
package progsync

// scaled is intstr.GetScaledValueFromIntOrPercent(maxUpdate, total, false).
// MODEL: the string is given already parsed: isString is
// maxUpdate.Type == intstr.String, valid is "the string is an integer
// followed by %", percent is that integer, and intVal is maxUpdate.IntVal.
// math.Floor(float64(p)*float64(total)/100) is p*total/100 for p >= 0,
// total >= 0. On an error the original returns 0.
// MODEL: trusted, because it is a model of a library function, and go_auto
// does not do the nonlinear product percent*total.
//
//lean:trusted
//lean:requires total >= 0 && total <= 1000000 && percent >= 0 && percent <= 1000000
//lean:ensures result1 == (!isString || valid)
//lean:ensures !isString ==> result0 == intVal
//lean:ensures isString && !valid ==> result0 == 0
//lean:ensures isString && valid ==> result0 == percent*total/100
func scaled(isString bool, valid bool, percent int, intVal int, total int) (int, bool) {
	if !isString {
		return intVal, true
	}
	if !valid {
		return 0, false
	}
	return percent * total / 100, true
}

// maxUpdateAllowed is the decision at progressive_sync.go:843-876 for a
// step that has maxUpdate set. MODEL: maxUpdate.StrVal != "0%" is
// notZeroLiteral. It returns maxUpdateAllowed.
//
// Contract, from the code comments, the log message and
// docs/operator-manual/applicationset/Progressive-Syncs.md:
//   - "AppSet has a invalid maxUpdate value ..., ignoring maxUpdate logic
//     for this step": an invalid value does not limit the step.
//   - "maxUpdate: 0 # if 0, no matched applications will be updated", and a
//     percent rounds down, "floored at 1 Application for >0%".
//
//lean:requires total >= 0 && total <= 1000000 && percent >= 0 && percent <= 1000000
//lean:requires updateCount >= 0 && updateCount <= total
//lean:requires intVal >= 0 && intVal <= 1000000
//lean:requires isString && valid ==> (notZeroLiteral == (percent != 0))
//lean:requires isString && !valid ==> notZeroLiteral
//lean:ensures isString && !valid ==> result
//lean:ensures isString && valid && percent == 0 ==> !result
//lean:ensures !isString ==> (result == (updateCount < intVal))
//fv:expect-fail docs/bugs/causes/31585-invalid-maxupdate-limits-step-to-one-application.md
func maxUpdateAllowed(isString bool, valid bool, notZeroLiteral bool, percent int, intVal int, total int, updateCount int) bool {
	allowed := true
	maxUpdateVal, ok := scaled(isString, valid, percent, intVal, total)
	if !ok {
		// MODEL: the original logs and records a validation issue here.
		allowed = true
	}
	if isString && notZeroLiteral && maxUpdateVal < 1 {
		maxUpdateVal = 1
	}
	if updateCount >= maxUpdateVal {
		allowed = false
	}
	return allowed
}

// maxUpdateAllowedFixed is maxUpdateAllowed with a possible fix: when the
// value is not valid, the step has no limit. It has the same contract,
// which go2lean proves.
//
//lean:requires total >= 0 && total <= 1000000 && percent >= 0 && percent <= 1000000
//lean:requires updateCount >= 0 && updateCount <= total
//lean:requires intVal >= 0 && intVal <= 1000000
//lean:requires isString && valid ==> (notZeroLiteral == (percent != 0))
//lean:requires isString && !valid ==> notZeroLiteral
//lean:ensures isString && !valid ==> result
//lean:ensures isString && valid && percent == 0 ==> !result
//lean:ensures !isString ==> (result == (updateCount < intVal))
func maxUpdateAllowedFixed(isString bool, valid bool, notZeroLiteral bool, percent int, intVal int, total int, updateCount int) bool {
	allowed := true
	maxUpdateVal, ok := scaled(isString, valid, percent, intVal, total)
	if ok {
		if isString && notZeroLiteral && maxUpdateVal < 1 {
			maxUpdateVal = 1
		}
		if updateCount >= maxUpdateVal {
			allowed = false
		}
	}
	return allowed
}
