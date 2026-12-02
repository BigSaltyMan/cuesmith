import (
	"math"
	"strings"
)

#Schema: close({
	id: number & math.MultipleOf(1) & >=1
	name: string & strings.MinRunes(1) & strings.MaxRunes(64)
	tier?: "free" | "pro"
})
