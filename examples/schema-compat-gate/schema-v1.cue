#Deployment: close({
	name: string & =~"^[a-z][a-z0-9-]{1,62}$"
	replicas: int & >=1 & <=50
	region: "us-east-1" | "eu-west-1"
	timeout: *30 | int & >=1 & <=300
})
