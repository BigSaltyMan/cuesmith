import (
	"net"
	"strings"
	"time"
)

// #ServiceConfig defines a closed schema for an HTTP microservice configuration.
#ServiceConfig: {
	name: string & strings.MinRunes(3) & strings.MaxRunes(64) & =~"^[a-z][a-z0-9-]*$"
	host: net.IPv4 | *"127.0.0.1"
	port: int & >=1 & <=65535 | *8080
	replicas: int & >=1 & <=50 | *2
	env: "dev" | "staging" | "prod" | *"dev"
	timeout: time.Duration | *"30s"
	tls?: {
		enabled: bool
		certPath?: string & strings.MinRunes(1)
	}
}
service: #ServiceConfig
