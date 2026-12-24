# Requirements

This file holds the mandatory requirements needed for this solution. 

> a node.js website which runs on AWS ECS - 2 instances in 2 different regions , connected by an ALB and WAF, it needs a CDN as well from AWS itself. It will need certificates baked in to IAC pipeline. It needs a postresql database solution with a primary and secondary setup in two different regions with a synchronous commit capability , along with a hourly backup.
>
> the iac pipeline has the option of scaling out to more instances , minimum no. of instances is 4 for AWS ECS per region
>
> a second deplyment pipeline  as well, which performs build and deploy from a gitlab branch - main branch
>
> the deployment pipeline follows a blue-green strategy by using using two Target Groups (Blue = Live, Green = Staging/Replacement) and two ALB Listeners (Production listener + Test listener).
>
> make sure to implement this in the IAC pipeline as well.
>
> these pipelines should work in gitlab CI
 
a small additional pipeline to run , which will display a small maintenance page from a static web app solution from AWS, this switch should operate from the ALB level
> the maintenance page is user controllable and when someone runs this pipeline it switches to the maintenance page, when they rerun it- it will switch back to the live website


>need a logic such that any other status other than 200 or 404 or 401 should always redirect a special custom error page, and the maintenance page is something that i switch one manually during routine maintenance


> AWS services in failure in one region should still keep the website running 100% , including database , ECS , ALB etc.
>
a new redis cache layer added on top of the PostgreSQL setup to cache queries and other data to speed up DB response


---