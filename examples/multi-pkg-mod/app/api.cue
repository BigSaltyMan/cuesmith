package app

import (
	"strings"
	svc "example.com/platform/schema"
	"example.com/platform/defaults"
)

_env: "prod"
services: api: defaults.#ProdService & svc.#Service & {
	name: strings.ToLower("Gateway-API")
	port: 8443
	tls: {
		enabled: true
		cert: "/etc/certs/api.pem"
	}
	labels: {
		env: _env
		tier: "edge"
	}
}
