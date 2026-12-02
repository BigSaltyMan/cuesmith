package schema

_defaultTimeout: "30s"

// #Port constrains a valid TCP/UDP service port number.
#Port: int & >=1 & <=65535

// #Service defines the base schema for platform microservices.
#Service: {
	name: string
	port: #Port
	replicas: int & >=1
	timeout: string | *_defaultTimeout
	tls?: {
		enabled: bool
		cert: string
	}
	labels?: [string]: string
}

// #LabelSet demonstrates an aliased pattern constraint for string labels.
#LabelSet: {
	labels?: [K=string]: string
}
