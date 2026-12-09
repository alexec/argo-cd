// Package appname is a scratch copy of util/argo/argo.go (argo-cd master
// 98e352c2a, lines 1338-1380): the code that gives the namespace of an
// application name that the argocd CLI sends (`argocd app get ns/name`).
// The code is copied with no change, except the contracts.
package appname

import "strings"

// parseName will split the qualified name into its components, which are separated by the delimiter.
// If delimiter is not contained in the string qualifiedName then returned namespace is defaultNs.
//
//lean:requires len(delim) > 0 && len(qualifiedName) < 1000
//lean:ensures true
func parseName(qualifiedName string, defaultNs string, delim string) (name string, namespace string) {
	t := strings.SplitN(qualifiedName, delim, 2)
	if len(t) == 2 {
		namespace = t[0]
		name = t[1]
	} else {
		namespace = defaultNs
		name = t[0]
	}
	return name, namespace
}

//lean:requires len(qualifiedAppName) < 1000
//lean:ensures true
func ParseFromQualifiedName(qualifiedAppName string, defaultNs string) (appName string, appNamespace string) {
	return parseName(qualifiedAppName, defaultNs, "/")
}

//lean:requires len(appName) < 1000
//lean:ensures true
func ParseInstanceName(appName string, defaultNs string) (string, string) {
	return parseName(appName, defaultNs, "_")
}

// AppInstanceName returns the value to be used for app instance labels from
// the combination of appName, appNs and defaultNs.
//
// The instance name of an app in the default namespace is its name.
//
//lean:requires len(appNs) < 1000 && len(appName) < 1000
//lean:ensures appNs == "" || appNs == defaultNs ==> result == appName
func AppInstanceName(appName, appNs, defaultNs string) string {
	if appNs == "" || appNs == defaultNs {
		return appName
	}
	return appNs + "_" + appName
}
