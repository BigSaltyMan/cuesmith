#Deployment: close({
	name: string & =~"^[a-z][a-z0-9-]{1,62}$"
	replicas: int & >=2 & <=50
	region: "us-east-1" | "eu-west-1" | "ap-southeast-1"
	timeout: *60 | int & >=1 & <=300
	owner: string
	dryRun?: bool
})
