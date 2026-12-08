//go:build fv

package sync

import (
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"

	synccommon "github.com/argoproj/argo-cd/gitops-engine/v3/pkg/sync/common"
	"github.com/argoproj/argo-cd/gitops-engine/v3/pkg/sync/hook"
	testingutils "github.com/argoproj/argo-cd/gitops-engine/v3/pkg/utils/testing"
)

// fvPassiveHook returns a PreSync hook of kind ConfigMap. A ConfigMap has no
// health check, so it has no state "completed". deletePolicy "" means that the
// hook has no delete policy annotation.
func fvPassiveHook(name string, deletePolicy synccommon.HookDeletePolicy) *unstructured.Unstructured {
	obj := testingutils.Unstructured(`{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"` + name + `"},"data":{"key":"value"}}`)
	obj.SetNamespace(testingutils.FakeArgoCDNamespace)
	testingutils.Annotate(obj, synccommon.AnnotationKeyHook, string(synccommon.HookTypePreSync))
	if deletePolicy != "" {
		testingutils.Annotate(obj, synccommon.AnnotationKeyHookDeletePolicy, string(deletePolicy))
	}
	obj.SetFinalizers([]string{hook.HookFinalizer})
	return obj
}

// fvPVCHook returns a PreSync hook of kind PersistentVolumeClaim without a
// delete policy annotation.
func fvPVCHook(name string) *unstructured.Unstructured {
	obj := testingutils.Unstructured(`{"apiVersion":"v1","kind":"PersistentVolumeClaim","metadata":{"name":"` + name + `"},"spec":{"accessModes":["ReadWriteOnce"],"resources":{"requests":{"storage":"1Gi"}}},"status":{"phase":"Bound"}}`)
	obj.SetNamespace(testingutils.FakeArgoCDNamespace)
	testingutils.Annotate(obj, synccommon.AnnotationKeyHook, string(synccommon.HookTypePreSync))
	obj.SetFinalizers([]string{hook.HookFinalizer})
	return obj
}
