// Production environment overlay unified with base.cue.
metadata: {
	namespace: "production"
	labels: env: "prod"
}
spec: {
	replicas: 6
	template: {
		metadata: labels: env: "prod"
		spec: containers: [
			{
				image: "ghcr.io/example/checkout-api:1.4.0"
				env: [
					{
						name: "APP_ENV"
						value: "prod"
					},
					{
						name: "LOG_LEVEL"
						value: "info"
					},
				]
				resources: {
					requests: {
						cpu: "500m"
						memory: "512Mi"
					}
					limits: {
						cpu: "2"
						memory: "2Gi"
					}
				}
			},
		]
	}
}
