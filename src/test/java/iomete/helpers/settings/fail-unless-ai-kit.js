// Fails the caller when ai-kit/version, read by helpers/settings/ai-kit.feature, counts the kit as
// deployed and answers 200 for another service. Does nothing when aiKit is null or not enabled.
function(aiKit) {
  if (aiKit && aiKit.status == 200 && aiKit.enabled && aiKit.service != 'iom-ai-kit') {
    karate.fail('ai-kit/version answered service "' + aiKit.service + '", expected iom-ai-kit');
  }
}
