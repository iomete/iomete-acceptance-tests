@lock=api
Feature: Spark job definition, secrets masked on request (redact)

  The V2 job route returns the template a job runs with. With redact=true it also masks what
  IOMETE's built-in Spark redaction pattern points at: environment variables and Spark settings
  whose name looks like a secret, and a -Dkey=value Java option whose key or value does.
  Without the flag the response is what the console has always read. Any other redact value is
  refused, so a mistyped flag never returns the secrets it meant to hide.

  Only those built-in rules are asserted. Arguments are masked with the administrator's log
  masking patterns, which are empty by default and differ per install.

  Background:
    * if (!platformAtLeast('4.2.0')) { karate.log('platform ' + platformVersion + ' predates redact on the job route, skipping'); karate.abort() }
    * url baseUrl
    * def jobName = 'karate-job-redact-' + runId
    * def jobsPath = 'api/v2/domains/' + domain + '/spark/jobs'

    # the job is only read, never run, so deleting it is enough.
    # Each step runs even when the one before it fails, and the first error is reported.
    * configure afterScenario =
      """
      function() {
        var steps = [
          () => karate.call('classpath:iomete/helpers/job/delete-job.feature', { name: jobName })
        ];
        var errors = [];
        steps.forEach(step => { try { step() } catch (e) { errors.push(e) } });
        if (errors.length) throw errors[0];
      }
      """
    # a repeat of `make test-one` keeps the run id, so start from a job that is not there
    * def cleared = call read('classpath:iomete/helpers/job/delete-job.feature') { name: '#(jobName)' }

  Scenario: a job read with redact=true hides its secret-looking settings, read without it shows them, and an unknown value is refused
    One job carries a secret under a name the pattern matches, next to a harmless value of each
    kind. An install's own patterns may already mask the environment variables and Spark settings
    without the flag, so only the Java options are asserted as sent, and the harmless map values
    are expected unchanged from the plain read. No run is needed: the job's own template is read.

    * def secret = 'hunter2-' + runId
    * def secretOption = '-Dkarate.secret.key=' + secret
    * def javaOptions = secretOption + ' -Dkarate.mode=prod'
    * def jobTemplate = { image: '#(sparkImage)', mainApplicationFile: 'local:///opt/spark/examples/src/main/python/pi.py', applicationType: 'python', arguments: ['2'], envVars: { KARATE_API_TOKEN: '#(secret)', KARATE_MODE: 'prod' }, javaOptions: '#(javaOptions)', sparkConf: { 'spark.karate.secret.key': '#(secret)', 'spark.karate.mode': 'prod' } }
    * def job = karate.call('classpath:iomete/helpers/job/create-job.feature', { name: jobName, jobApi: 'v2', jobTemplate: jobTemplate })

    # the console's read: no flag, the Java options come back as sent
    Given path jobsPath, job.jobId
    When method get
    Then status 200
    And match response.template.javaOptions contains secretOption
    And match response.template.javaOptions contains '-Dkarate.mode=prod'
    * def plainEnvMode = response.template.envVars.KARATE_MODE
    * def plainSparkMode = response.template.sparkConf['spark.karate.mode']

    # an agent's read: the secret-looking values are masked, the harmless ones are not
    Given path jobsPath, job.jobId
    And param redact = 'true'
    When method get
    Then status 200
    And match response.template.envVars.KARATE_API_TOKEN == '******'
    And match response.template.envVars.KARATE_MODE == plainEnvMode
    And match response.template.sparkConf['spark.karate.secret.key'] == '******'
    And match response.template.sparkConf['spark.karate.mode'] == plainSparkMode
    # whole options, so a value only partly masked fails
    * def maskedOptions = response.template.javaOptions.split(' ')
    And match maskedOptions contains '-Dkarate.secret.key=******'
    And match maskedOptions contains '-Dkarate.mode=prod'
    And match response.template.javaOptions !contains secret

    # a value that is neither true nor false is refused rather than read as false
    Given path jobsPath, job.jobId
    And param redact = 'yes'
    When method get
    Then status 400
    And match response.template == '#notpresent'
