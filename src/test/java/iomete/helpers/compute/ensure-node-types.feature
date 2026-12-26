@ignore
Feature: Register the suite's own small node types (plumbing).
  The stock types are sized for real workloads, so overlapping runs do not fit the test
  environment's namespace quota. Registered once per run, shared and never deleted:
    karate.callSingle('classpath:iomete/helpers/compute/ensure-node-types.feature')

  Spark compute drivers and executors default to 750m CPU each. Measured usage stays
  well below half of 750m, and the pair fits small planes where 1500m each could
  not schedule. Memory sizes the JVM heap.
  Doris has separate node types because it checks both CPU and memory at creation and start.

  Scenario: register the missing ones, update the ones whose sizes drifted
    # memory in MB, cpu in millicores; nodeTypeCpu/nodeTypeMemory override them for a small target
    * def cpu = function(dflt){ return nodeTypeCpu > 0 ? nodeTypeCpu : dflt }
    * def mem = function(dflt){ return nodeTypeMemory > 0 ? nodeTypeMemory : dflt }
    * def sharedCpu = function(dflt){ return sharedComputeCpu > 0 ? sharedComputeCpu : cpu(dflt) }
    * def wanted =
      """
      [
        { name: 'karate-xs', description: 'iomete-api-testing-suite: job runs', memory: '#(mem(2048))', cpu: '#(cpu(1000))', spot: false, components: ['DRIVER', 'EXECUTOR'] },
        { name: 'karate-driver', description: 'iomete-api-testing-suite: compute drivers', memory: '#(mem(3072))', cpu: '#(cpu(750))', spot: false, components: ['DRIVER'] },
        { name: 'karate-exec', description: 'iomete-api-testing-suite: compute executors', memory: '#(mem(2048))', cpu: '#(cpu(750))', spot: false, components: ['EXECUTOR'] },
        { name: 'karate-shared-driver', description: 'iomete-api-testing-suite: shared SQL compute driver', memory: '#(mem(3072))', cpu: '#(sharedCpu(750))', spot: false, components: ['DRIVER'] },
        { name: 'karate-shared-exec', description: 'iomete-api-testing-suite: shared SQL compute executor', memory: '#(mem(2048))', cpu: '#(sharedCpu(750))', spot: false, components: ['EXECUTOR'] },
        { name: 'karate-jupyter', description: 'iomete-api-testing-suite: Jupyter containers', memory: 1024, cpu: 500, spot: false, components: ['DRIVER'] }
      ]
      """

    # Doris enforces these minimums even on targets that shrink the Spark node types.
    * def dorisTypes =
      """
      [
        { name: 'karate-doris-fe', description: 'iomete-api-testing-suite: Doris frontends', memory: 4096, cpu: 500, spot: false, components: ['DRIVER'] },
        { name: 'karate-doris-be', description: 'iomete-api-testing-suite: Doris backends', memory: 8192, cpu: 1000, spot: false, components: ['EXECUTOR'] }
      ]
      """
    * def wanted = dorisComputesEnabled ? wanted.concat(dorisTypes) : wanted

    Given url baseUrl
    And path 'api/v1/admin/node-types'
    When method get
    Then status 200
    * def have = response
    * def missing = wanted.filter(t => !have.find(x => x.name == t.name))
    * def registered = call read('classpath:iomete/helpers/compute/register-node-type.feature') missing

    # a size change reaches environments where the types already exist only through this update
    * def drifted = wanted.filter(t => { var h = have.find(x => x.name == t.name); return h && (h.cpu != t.cpu || h.memory != t.memory) })
    * def updated = call read('classpath:iomete/helpers/compute/update-node-type.feature') drifted
