@lock=job2
Feature: Spark job run logs, the line limits (lines, maxLineLength), the run-based default range and the run-level download

  The V2 run log routes take two optional limits: `lines` keeps the newest N lines and sends
  X-Log-Lines-Truncated, `maxLineLength` cuts longer lines to at most that length, ending with
  " ...[cut]", and sends X-Log-Lines-Shortened (how many were cut). Neither header
  is sent when its parameter is absent. Without `range` the read reaches back to the run's start.
  The run-level download returns the whole driver log as an octet stream.

  One SparkPi run serves every check, read after it completes: the driver pod is kept for about
  an hour. Only the shape is asserted, plus SparkPi's result line to show the right log came back.

  Background:
    * if (!platformAtLeast('4.2.0')) { karate.log('platform ' + platformVersion + ' predates the run log line limits, skipping'); karate.abort() }
    * url baseUrl
    * def jobName = 'karate-spark-log-limits-' + runId
    * def jobsPath = 'api/v2/domains/' + domain + '/spark/jobs'
    * def marker = ' ...[cut]'
    # the first value of a response header, matched without regard to case; null when absent
    * def header = function(name) { var key = Object.keys(responseHeaders).find(k => k.toLowerCase() == name.toLowerCase()); return key ? responseHeaders[key][0] : null }

    # a job with an active run cannot be deleted, so kill first
    * configure afterScenario =
      """
      function() {
        var job = karate.get('job');
        if (job) karate.call('classpath:iomete/helpers/job/kill-active-runs.feature', { jobId: job.jobId });
        karate.call('classpath:iomete/helpers/job/delete-job.feature', { name: jobName });
      }
      """
    # a repeat of `make test-one` keeps the run id, so start from a job with no earlier runs
    * def cleared = call read('classpath:iomete/helpers/job/delete-job.feature') { name: '#(jobName)' }

  Scenario: the run log routes cap the line count and the line length, and send the headers only when asked
    * def job = karate.call('classpath:iomete/helpers/job/create-job.feature', { name: jobName, jobApi: 'v2', jobFlow: 'PRIORITY' })
    * def result = karate.call('classpath:iomete/helpers/job/run-job.feature', { jobId: job.jobId, runJobApi: 'v2' })
    And match result.run.driverStatus == 'COMPLETED'
    * def appId = result.run.id

    Given path jobsPath, job.jobId, 'runs', appId, 'instances'
    When method get
    Then status 200
    * def driverPod = response.find(p => p.name.endsWith(appId + '-driver'))
    And match driverPod == '#notnull'

    # no range: the default reaches back to the run's start. The logs lag the run's end, so wait
    # for SparkPi's result line, near the end of the driver's output
    * configure retry = { count: 12, interval: 5000 }
    Given path jobsPath, job.jobId, 'runs', appId, 'logs'
    And retry until responseStatus == 200 && response.find(l => l.logLine.includes('Pi is roughly')) != null
    When method get
    Then status 200
    And match each response == { date: '#number', logLine: '#string' }
    And match header('X-Log-Lines-Truncated') == null
    And match header('X-Log-Lines-Shortened') == null
    * def allLines = response
    * def dates = allLines.map(l => l.date)
    # oldest first
    And match dates == dates.slice().sort((a, b) => a - b)

    # the whole driver log through the run's own download, an octet stream
    Given path jobsPath, job.jobId, 'runs', appId, 'logs', 'download'
    When method get
    Then status 200
    * def downloaded = new java.lang.String(responseBytes, 'UTF-8')
    And match downloaded contains 'Pi is roughly'

    # lines: the newest N. Six lines are the reference, and five must be the newest five of them
    Given path jobsPath, job.jobId, 'runs', appId, 'logs'
    And param lines = 6
    When method get
    Then status 200
    And match response == '#[6]'
    * def newestSix = response

    Given path jobsPath, job.jobId, 'runs', appId, 'logs'
    And param lines = 5
    When method get
    Then status 200
    And match response == newestSix.slice(1)
    And match each response == { date: '#number', logLine: '#string' }
    # true when as many lines as asked for came back, so older lines may exist
    And match header('X-Log-Lines-Truncated') == 'true'
    And match header('X-Log-Lines-Shortened') == null

    # maxLineLength: no line longer than 100, and the header counts the lines that end with the marker
    Given path jobsPath, job.jobId, 'runs', appId, 'logs'
    And param maxLineLength = 100
    When method get
    Then status 200
    And match each response contains { logLine: '#? _.length <= 100' }
    # what the full read says must be cut, and how each cut line must look
    * def overlong = allLines.filter(l => l.logLine.length > 100)
    And assert overlong.length > 0
    * def expectedCut = overlong.map(l => l.logLine.substring(0, 100 - marker.length) + marker)
    * def shownLines = response.map(l => l.logLine)
    And match shownLines contains expectedCut
    * def cut = response.filter(l => l.logLine.endsWith(marker))
    And assert cut.length >= overlong.length
    * def cutCount = '' + cut.length
    And match header('X-Log-Lines-Shortened') == cutCount
    And match header('X-Log-Lines-Truncated') == null

    # only range: neither header
    Given path jobsPath, job.jobId, 'runs', appId, 'logs'
    And param range = '1h'
    When method get
    Then status 200
    And match header('X-Log-Lines-Truncated') == null
    And match header('X-Log-Lines-Shortened') == null

    # both limits together
    Given path jobsPath, job.jobId, 'runs', appId, 'logs'
    And param lines = 5
    And param maxLineLength = 100
    When method get
    Then status 200
    And match response == '#[5]'
    And match each response contains { logLine: '#? _.length <= 100' }
    And match header('X-Log-Lines-Truncated') == 'true'
    * def cutCount = '' + response.filter(l => l.logLine.endsWith(marker)).length
    And match header('X-Log-Lines-Shortened') == cutCount

    # the driver pod's own route takes the same limits, and also needs no range
    Given path jobsPath, job.jobId, 'runs', appId, 'instances', driverPod.name, 'logs'
    And param lines = 5
    When method get
    Then status 200
    And match response == '#[5]'
    And match each response == { date: '#number', logLine: '#string' }
    And match header('X-Log-Lines-Truncated') == 'true'
    And match header('X-Log-Lines-Shortened') == null
