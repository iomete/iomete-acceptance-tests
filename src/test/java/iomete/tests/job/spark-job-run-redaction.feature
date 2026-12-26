@lock=job
Feature: Spark job run detail, secrets masked on request (redact)

  The V2 run detail route returns the configuration a run ran with. With redact=true it also
  masks what IOMETE's built-in Spark redaction pattern points at: environment variables and
  Spark settings whose name looks like a secret, and a -Dkey=value Java option whose key or
  value does. Without the flag the response is what the console has always read. Any other
  redact value is refused, so a mistyped flag never returns the secrets it meant to hide.

  Only those built-in rules are asserted. Arguments and the driver error are masked with the
  administrator's log masking patterns, which are empty by default and differ per install.

  Background:
    * if (!platformAtLeast('4.2.0')) { karate.log('platform ' + platformVersion + ' predates redact on the run detail route, skipping'); karate.abort() }
    * url baseUrl
    * def jobName = 'karate-spark-redact-' + runId
    * def jobsPath = 'api/v2/domains/' + domain + '/spark/jobs'

    # a job with an active run cannot be deleted, so kill first; runs outlive the job anyway.
    # Each step runs even when the one before it fails, and the first error is reported.
    * configure afterScenario =
      """
      function() {
        var job = karate.get('job');
        var steps = [
          () => { if (job) karate.call('classpath:iomete/helpers/job/kill-active-runs.feature', { jobId: job.jobId }) },
          () => karate.call('classpath:iomete/helpers/job/delete-job.feature', { name: jobName })
        ];
        var errors = [];
        steps.forEach(step => { try { step() } catch (e) { errors.push(e) } });
        if (errors.length) throw errors[0];
      }
      """
    # a repeat of `make test-one` keeps the run id, so start from a job with no earlier runs
    * def cleared = call read('classpath:iomete/helpers/job/delete-job.feature') { name: '#(jobName)' }

  Scenario: a run read with redact=true hides its secret-looking settings, read without it shows them, and an unknown value is refused
    One SparkPi run carries a secret under a name the pattern matches, next to a harmless value of
    each kind. An install's own patterns may already mask the environment variables and Spark
    settings without the flag, so only the Java options are asserted as sent, and the harmless
    map values are expected unchanged from the plain read.

    * def job = karate.call('classpath:iomete/helpers/job/create-job.feature', { name: jobName, jobApi: 'v2', jobFlow: 'PRIORITY' })
    * def secret = 'hunter2-' + runId
    * def secretOption = '-Dkarate.secret.key=' + secret
    * def javaOptions = secretOption + ' -Dkarate.mode=prod'
    * def overrides = { arguments: ['2'], envVars: { KARATE_API_TOKEN: '#(secret)', KARATE_MODE: 'prod' }, javaOptions: '#(javaOptions)', sparkConf: { 'spark.karate.secret.key': '#(secret)', 'spark.karate.mode': 'prod' } }
    * def result = karate.call('classpath:iomete/helpers/job/run-job.feature', { jobId: job.jobId, runJobApi: 'v2', runOverrides: overrides })
    And match result.run.driverStatus == 'COMPLETED'
    * def appId = result.run.id

    # the console's read: no flag, the Java options come back as sent
    Given path jobsPath, job.jobId, 'runs', appId
    When method get
    Then status 200
    And match response.config.javaOptions contains secretOption
    And match response.config.javaOptions contains '-Dkarate.mode=prod'
    * def plainEnvMode = response.config.envVars.KARATE_MODE
    * def plainSparkMode = response.config.sparkConf['spark.karate.mode']

    # an agent's read: the secret-looking values are masked, the harmless ones are not
    Given path jobsPath, job.jobId, 'runs', appId
    And param redact = 'true'
    When method get
    Then status 200
    And match response.config.envVars.KARATE_API_TOKEN == '******'
    And match response.config.envVars.KARATE_MODE == plainEnvMode
    And match response.config.sparkConf['spark.karate.secret.key'] == '******'
    And match response.config.sparkConf['spark.karate.mode'] == plainSparkMode
    # whole options, so a value only partly masked fails
    * def maskedOptions = response.config.javaOptions.split(' ')
    And match maskedOptions contains '-Dkarate.secret.key=******'
    And match maskedOptions contains '-Dkarate.mode=prod'
    And match response.config.javaOptions !contains secret

    # a value that is neither true nor false is refused rather than read as false
    Given path jobsPath, job.jobId, 'runs', appId
    And param redact = 'yes'
    When method get
    Then status 400
    And match response.config == '#notpresent'
