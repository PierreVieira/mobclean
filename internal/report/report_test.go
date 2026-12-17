package report

import (
	"bytes"
	"encoding/json"
	"testing"
)

func TestCleanResultHasEmptyListsNotNulls(t *testing.T) {
	var buf bytes.Buffer
	if err := WriteJSON(&buf, NewCleanResult()); err != nil {
		t.Fatal(err)
	}
	var got map[string]any
	if err := json.Unmarshal(buf.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"removed", "failed", "skipped"} {
		if list, ok := got[key].([]any); !ok || len(list) != 0 {
			t.Errorf("%s = %v, want []", key, got[key])
		}
	}
	if _, ok := got["error"]; ok {
		t.Error("error must be left out when there is none")
	}
}
