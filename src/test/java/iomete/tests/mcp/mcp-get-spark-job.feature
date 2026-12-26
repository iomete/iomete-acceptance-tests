@lock=api
Feature: MCP server - get_spark_job reads one Spark job definition with its secrets masked

  get_spark_job reads the platform's get job route (always with redact=true) and returns the
  job's definition: its identity, type, schedule and the template it runs with. It is hidden unless
  the server runs with MCP_SPARK_JOBS_TOOLS_ENABLED=true, a setting no platform API shows, so the
  feature asks tools/list: it skips with a log line where the tool is not listed, and fails there
  when IOMETE_REQUIRE_SPARK_JOBS_TOOL=true (the one flag that turns on the other Spark job tools too).
  Jobs are created through the suite's own helper, named after the run, and never started: the
  definition is all the tool reads. Each scenario deletes its job afterwards.

  Background:
    * url baseUrl
    * if (!platformAtLeast('4.0.0')) { karate.log('MCP ships from 4.0.0, skipping on ' + platformVersion); karate.abort() }
    * if (!mcpServerEnabled) { karate.log('MCP is off on this environment, skipping'); karate.abort() }
    # the flag turns on the server and its /mcp route together, so a wrong answer here is a fault
    Given url mcpBaseUrl
    And path 'mcp', 'version'
    When method get
    Then status 200
    And match response.service == 'iom-mcp-server'
    * url baseUrl
    * read('classpath:iomete/helpers/mcp/require-tool.js')('get_spark_job', 'IOMETE_REQUIRE_SPARK_JOBS_TOOL')
    * def callTool = function(args, allowToolError){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: 'get_spark_job', args: args, allowToolError: !!allowToolError }) }
    * def jobsPath = 'api/v2/domains/' + domain + '/spark/jobs'
    * def jobName = 'karate-mcp-job-' + runId
    # the job is never started, so deleting it is all the cleanup it needs; a no-op when none was made
    * configure afterScenario = function(){ karate.call('classpath:iomete/helpers/job/delete-job.feature', { name: jobName }) }

  Scenario: a job is returned with its identity, its type and the template it runs with
    The job is created through the V2 API and never run. The template keeps the platform's own key
    names, and the values are the ones the job was created with.
    * def template = { image: '#(sparkImage)', mainApplicationFile: 'local:///opt/spark/examples/src/main/python/pi.py', applicationType: 'python', arguments: ['3'], envVars: { MCP_KARATE_MODE: 'prod' }, javaOptions: '-Dmcp.karate.mode=prod', sparkConf: { 'spark.mcp.karate.mode': 'prod' } }
    * def job = karate.call('classpath:iomete/helpers/job/create-job.feature', { name: jobName, jobApi: 'v2', jobTemplate: template })
    * def got = callTool({ domain: domain, job_id: job.jobId })
    * def result = got.structuredContent
    # the platform adds fields over time, so only the keys a job always has are pinned
    * match result contains { job_id: '#(job.jobId)', name: '#(jobName)', job_type: 'MANUAL', template: '#object', created_at: '#present', created_by: '#string' }
    * match result.resolved_domain.id == domain
    # a job's status, bundle and permissions are never returned
    * def keys = karate.keysOf(result)
    * match keys !contains 'status'
    * match keys !contains 'bundle'
    * match keys !contains 'permissions'
    * match result.template.arguments == ['3']
    * match result.template.envVars.MCP_KARATE_MODE == 'prod'
    * match result.template.sparkConf['spark.mcp.karate.mode'] == 'prod'
    * match result.template.javaOptions contains '-Dmcp.karate.mode=prod'

  Scenario: the secrets of a job are masked in the tool's answer and not in the platform's plain read
    An environment's admin patterns can mask a Spark setting or an environment variable even
    without redact, so those two only prove the mask shows. The Java option is the proof: the
    platform masks it only with redact=true, so the plain read below must return it as sent,
    or this scenario could pass on a platform that masks nothing, or everything.
    # the MCP server always asks for redact, but an older platform ignores it
    * if (!platformAtLeast('4.2.0')) { karate.log('platform ' + platformVersion + ' predates redact on the get job route, skipping'); karate.abort() }
    * def secret = 'hunter2-' + runId
    * def secretOption = '-Dmcp.karate.password=' + secret
    * def options = secretOption + ' -Dmcp.karate.mode=prod'
    * def template = { image: '#(sparkImage)', mainApplicationFile: 'local:///opt/spark/examples/src/main/python/pi.py', applicationType: 'python', arguments: ['2'], envVars: { MCP_KARATE_PASSWORD: '#(secret)', MCP_KARATE_MODE: 'prod' }, javaOptions: '#(options)', sparkConf: { 'spark.mcp.karate.password': '#(secret)', 'spark.mcp.karate.mode': 'prod' } }
    * def job = karate.call('classpath:iomete/helpers/job/create-job.feature', { name: jobName, jobApi: 'v2', jobTemplate: template })
    # the platform's plain read, as the console has always read it
    Given path jobsPath, job.jobId
    When method get
    Then status 200
    And match response.template.javaOptions contains secretOption
    # the tool's read
    * def got = callTool({ domain: domain, job_id: job.jobId })
    * def masked = got.structuredContent.template
    * match masked.envVars.MCP_KARATE_PASSWORD == '******'
    * match masked.sparkConf['spark.mcp.karate.password'] == '******'
    * def maskedOptions = masked.javaOptions.split(' ')
    * match maskedOptions contains '-Dmcp.karate.password=******'
    # the harmless values of each kind stay
    * match maskedOptions contains '-Dmcp.karate.mode=prod'
    * match masked.envVars.MCP_KARATE_MODE == 'prod'
    * match masked.sparkConf['spark.mcp.karate.mode'] == 'prod'
    # the secret is nowhere in what the tool returned, in any field
    * def everything = JSON.stringify(got.result)
    * match everything !contains secret

  Scenario: an unknown job is the platform's own not-found error, passed through
    * def unknownJob = java.util.UUID.randomUUID().toString()
    * def failed = callTool({ domain: domain, job_id: unknownJob }, true)
    * match failed.result.isError == true
    * match failed.structuredContent.code == 'error.not_found'
