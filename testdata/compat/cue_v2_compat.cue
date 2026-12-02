import (
	"math"
	"strings"
)

#Schema: close({
	id: number & math.MultipleOf(1) & >=0
	name: string & strings.MinRunes(1)
	tier?: "free" | "pro" | "enterprise"
	note?: string
})
