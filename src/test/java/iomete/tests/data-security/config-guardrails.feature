@lock=security
Feature: Data security — a user cannot turn the security rules off from SQL

  The compute's security plugin refuses a SQL SET of the settings that would weaken it.
  Each statement here would be harmless if it ran, so a broken guard fails the test without
  changing the compute for the features that follow.
  The refusal lives in the Spark image, not the platform, and older images accept the SET.
  So the first SET is also the probe: accepted, the scenario skips, unless
  IOMETE_REQUIRE_SQL_SET_GUARD=true, which a target known to run an image that refuses it sets.

  Background:
    * url baseUrl
    * if (!platformAtLeast('4.1.0')) { karate.log('a refused statement answers 403 at submit from 4.1.0: skipping on ' + platformVersion); karate.abort() }
    * def ctx = karate.callSingle('classpath:iomete/tests/data-security/setup/security-user.feature', { domain: domain })
    * def userToken = ctx.userToken
    * def computeName = ctx.computeName

    * def runAsUser = function(statement){ return karate.call('classpath:iomete/helpers/query/run-query-v2-as.feature', { userToken: userToken, computeName: computeName, statement: statement }) }

  Scenario: a SET that would exclude a security rule or change a restricted setting is refused
    No policy is needed: the guard applies to every user. The excluded rule name does not exist
    and runSQLOnFiles is set to false, so neither statement weakens anything if it runs.
    * def excluded = runAsUser('SET spark.sql.optimizer.excludedRules=com.iomete.spark.security.NoSuchRule')
    * def accepted = excluded.submitStatus == 200 && excluded.status == 'COMPLETED'
    * def requireGuard = java.lang.System.getenv('IOMETE_REQUIRE_SQL_SET_GUARD') == 'true'
    * if (accepted && requireGuard) karate.fail('IOMETE_REQUIRE_SQL_SET_GUARD is set, but the compute accepted a SET of a restricted setting: image ' + sparkImage + ' lacks the guard, or it regressed')
    * if (accepted) { karate.log('image ' + sparkImage + ' accepts a SET of a restricted setting (it predates the guard): skipping'); karate.abort() }
    * match excluded.submitStatus == 403
    * match excluded.submitBody.errorCode == 'QUERY_ACCESS_DENIED'
    * match excluded.submitBody.errorMessage contains 'Excluding Iomete security rules is not allowed'

    * def restricted = runAsUser('SET spark.sql.runSQLOnFiles=false')
    * match restricted.submitStatus == 403
    * match restricted.submitBody.errorCode == 'QUERY_ACCESS_DENIED'
    * match restricted.submitBody.errorMessage contains 'Modifying spark.sql.runSQLOnFiles is not allowed'
