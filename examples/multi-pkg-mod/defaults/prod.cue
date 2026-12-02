package defaults

import "example.com/platform/schema"

// #ProdService specializes schema.#Service with production replica defaults.
#ProdService: schema.#Service & {
	replicas: *3 | int & >=2
}
