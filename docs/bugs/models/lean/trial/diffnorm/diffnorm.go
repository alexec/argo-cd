// Package diffnorm is a scratch copy of gitops-engine/pkg/diff/diff.go
// (argo-cd master 98e352c2a) for the go2lean 0.5.0 trial.
//
// MODEL: go2lean 0.5.0 cannot hold map[string]any with nested maps in an any.
// The object is remodelled as a closed type: an annotations value is absent,
// null, or a map. Only metadata is kept. The control flow of the original
// removeNamespaceAnnotation (diff.go:619-642) is kept, with one change for
// each `any` operation.
package diffnorm

// MODEL: a value of metadata.annotations in an unstructured object.
type Annot struct {
	Present bool // the key "annotations" exists
	IsNull  bool // its value is nil
	IsMap   bool // its value is a map[string]any
	Entries map[string]string
}

// MODEL: metadata of an unstructured object (metadata is a map[string]any).
type Metadata struct {
	HasNamespace bool
	Namespace    string
	Annotations  Annot
}

// The result has no namespace, and no null or empty annotations.
//
//lean:ensures !result.HasNamespace
//lean:ensures !(result.Annotations.Present && result.Annotations.IsNull)
//lean:ensures !(result.Annotations.Present && result.Annotations.IsMap && len(result.Annotations.Entries) == 0)
func removeNamespaceAnnotation(m Metadata) Metadata {
	m.HasNamespace = false
	m.Namespace = ""
	if m.Annotations.Present {
		shouldDelete := false
		if m.Annotations.IsNull {
			shouldDelete = true
		} else {
			if m.Annotations.IsMap && len(m.Annotations.Entries) == 0 {
				shouldDelete = true
			}
		}
		if shouldDelete {
			m.Annotations = Annot{}
		}
	}
	return m
}
