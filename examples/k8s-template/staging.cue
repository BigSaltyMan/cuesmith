// Staging environment overlay unified with base.cue.
metadata: {
	namespace: "staging"
	labels: env: "staging"
}
spec: {
	replicas: 2
	template: {
		metadata: labels: env: "staging"
		spec: containers: [
			{
				image: "ghcr.io/example/checkout-api:1.4.0-rc.1"
				env: [
					{
						name: "APP_ENV"
						value: "staging"
					},
					{
						name: "LOG_LEVEL"
						value: "debug"
					},
				]
				resources: {
					requests: {
						cpu: "100m"
						memory: "128Mi"
					}
					limits: {
						cpu: "500m"
						memory: "512Mi"
					}
				}
			},
		]
	}
}
