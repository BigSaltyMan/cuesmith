package app

import (
	"strings"
	"example.com/platform/defaults"
)

services: worker: defaults.#ProdService & {
	name: strings.ToLower("Billing-Worker")
	port: 9090
	replicas: 4
	labels: {
		env: _env
		tier: "async"
	}
}
