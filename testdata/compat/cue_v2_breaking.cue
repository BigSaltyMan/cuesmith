import (
	"math"
	"strings"
)

#Schema: close({
	id: number & math.MultipleOf(1) & >=10
	name: string & strings.MinRunes(1) & strings.MaxRunes(32)
	tier?: "pro"
	email: string
})
