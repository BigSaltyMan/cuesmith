import (
	"list"
	"strings"
)

// #EnvVar constrains a container environment variable entry.
#EnvVar: {
	name: string & =~"^[A-Z_][A-Z0-9_]*$"
	value: string
}

// #ContainerPort constrains a container port mapping.
#ContainerPort: {
	name?: string & =~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$"
	containerPort: int & >=1 & <=65535
	protocol: "TCP" | "UDP" | *"TCP"
}

// #ResourceQuantity validates Kubernetes CPU/memory quantity strings.
#ResourceQuantity: string & =~"^[0-9]+(\\.[0-9]+)?(m|Ki|Mi|Gi|Ti|K|M|G|T)?$"

// #Resources constrains container CPU and memory requests/limits.
#Resources: {
	requests: {
		cpu: #ResourceQuantity | *"100m"
		memory: #ResourceQuantity | *"128Mi"
	}
	limits: {
		cpu: #ResourceQuantity | *"500m"
		memory: #ResourceQuantity | *"512Mi"
	}
}

// #Container constrains a single Kubernetes Pod container spec.
#Container: {
	name: string & =~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$"
	image: string & strings.MinRunes(1) & strings.MaxRunes(256)
	ports?: [...#ContainerPort] & list.MinItems(1)
	env?: [...#EnvVar]
	resources: #Resources
}

// #Deployment is a closed Kubernetes apps/v1 Deployment definition.
#Deployment: {
	apiVersion: "apps/v1"
	kind: "Deployment"
	metadata: {
		name: string & =~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$"
		namespace: string & =~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" | *"default"
		labels: [string]: string
	}
	spec: {
		replicas: int & >=1 & <=100 | *1
		selector: {
			matchLabels: [string]: string
		}
		template: {
			metadata: {
				labels: [string]: string
			}
			spec: {
				containers: [...#Container] & list.MinItems(1)
			}
		}
	}
}

// Base Deployment configuration shared across all environments.
#Deployment
let appName = "checkout-api"
metadata: {
	name: appName
	labels: {
		app: appName
		"app.kubernetes.io/managed-by": "cuesmith"
	}
}
spec: {
	selector: matchLabels: app: appName
	template: {
		metadata: labels: app: appName
		spec: containers: [
			{
				name: appName
				ports: [
					{
						name: "http"
						containerPort: 8080
					},
				]
			},
		]
	}
}
