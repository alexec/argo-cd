// Package syncwindow has copies of SyncWindows.hasDeny and
// SyncWindows.manualEnabled from pkg/apis/application/v1alpha1/types.go:3700
// and :3732 (argo-cd commit 59b359e41). Changes are marked "MODEL:".
package syncwindow

// Window is a SyncWindow. MODEL: Kind == "deny" is Deny; only ManualSync is kept.
type Window struct {
	Deny       bool
	ManualSync bool
}

// hasDeny is a copy of the original. MODEL: the SyncWindows pointer is a
// slice; a nil pointer is an empty slice.
//
// Contract (its doc comment): the first result is true if a deny window is
// found; the second is true if all deny windows have manual sync enabled.
//
//lean:ensures result0 == (exists i int :: 0 <= i && i < len(w) && w[i].Deny)
//lean:ensures result1 == (result0 && (forall i int :: 0 <= i && i < len(w) && w[i].Deny ==> w[i].ManualSync))
func hasDeny(w []Window) (bool, bool) {
	if len(w) == 0 {
		return false, false
	}
	denyFound := false
	manualEnabled := false
	//lean:invariant denyFound == (exists j int :: 0 <= j && j < iterations() && w[j].Deny)
	//lean:invariant manualEnabled == (denyFound && (forall j int :: 0 <= j && j < iterations() && w[j].Deny ==> w[j].ManualSync))
	for _, a := range w {
		if a.Deny {
			if !denyFound || manualEnabled {
				manualEnabled = a.ManualSync
			}
			denyFound = true
		}
	}
	return denyFound, manualEnabled
}
