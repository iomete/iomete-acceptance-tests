package iomete;

import io.karatelabs.core.RunEvent;
import io.karatelabs.core.RunEventType;
import io.karatelabs.core.Runner;
import io.karatelabs.core.ScenarioResult;
import io.karatelabs.core.ScenarioRunEvent;
import io.karatelabs.core.SuiteRunEvent;
import io.karatelabs.junit6.JUnitBridgeListener;
import io.karatelabs.junit6.StreamingTestIterator;
import io.karatelabs.junit6.TestEvent;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.DynamicNode;
import org.junit.jupiter.api.TestFactory;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import io.karatelabs.gherkin.Feature;
import io.karatelabs.gherkin.FeatureSection;
import io.karatelabs.gherkin.Tag;

import java.io.IOException;
import java.io.InputStream;
import java.net.URISyntaxException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.stream.Stream;

class ApiTest {

    // Where the progress lines go. logback-test.xml has to keep this at INFO, since the root
    // logger is WARN.
    private static final Logger PROGRESS = LoggerFactory.getLogger("karate.progress");

    // How many scenarios have finished out of how many, for the outcome lines.
    private static final ProgressTracker TRACKER = new ProgressTracker();

    // How long to wait for the next scenario to report before giving up on the run. Kept under
    // the workflow's own timeout, so a hung suite fails here, with a report, rather than
    // being killed by GitHub. It is a gap between scenarios, not a budget for the whole run.
    static final long EVENT_TIMEOUT_MINUTES = 30;

    // The lanes a test feature names in its @lock tag; see "Running" in AGENTS.md.
    private static final Set<String> LANES = Set.of("spark", "job", "job2", "stream", "sql", "security", "maintenance", "doris", "namespace", "api");

    static final String TESTS = "classpath:iomete/tests";

    // Quarantined scenarios are left out unless a run asks for them by tag; our CI runs them
    // in a pass of their own that never decides the verdict.
    static final String NOT_QUARANTINED = "~@quarantine";

    // A customer's own tests, outside src so a release never replaces them. Run when present.
    static final String CUSTOM_TESTS = "custom-tests";

    // Karate holds a thread permit while a scenario waits for its lock, so give every scenario
    // one and let the lanes alone decide what runs.
    static final int THREADS = 1000;

    private static final int SHORT_SHA = 7;

    // git can block on a stuck lock, and this runs before the watchdog starts
    private static final long GIT_TIMEOUT_SECONDS = 5;

    // This is what `Karate.run("classpath:iomete/tests")` does, spelled out, because the JUnit
    // wrapper takes no RunListener and the progress lines need one: an `afterScenario` hook in
    // karate-config.js would have been the easier route, but a feature that sets its own
    // teardown replaces it, and nine of ours do. Only tests/ is scanned: features in helpers/
    // and */setup/ run when called.
    @TestFactory
    Stream<DynamicNode> testAll() throws IOException, URISyntaxException {
        PROGRESS.info("Suite commit: {}", commit());
        // Karate falls back to KARATE_OPTIONS, so the exclusion has to reach that too
        String options = excludeQuarantined(firstSet(System.getProperty("karate.options"), System.getenv("KARATE_OPTIONS")));
        if (options != null) {
            System.setProperty("karate.options", options);
        }
        checkLanes(options);
        if (runsCustomTests(options)) {
            PROGRESS.info("Also running your tests in {}", Path.of(CUSTOM_TESTS).toAbsolutePath());
        }

        LinkedBlockingQueue<TestEvent> events = new LinkedBlockingQueue<>();
        JUnitBridgeListener bridge = new JUnitBridgeListener(events, true);
        Runner.Builder builder = Runner.builder()
                .path(testPaths())
                .tags(NOT_QUARANTINED)
                .resultListener(bridge)
                .listener(ApiTest::logProgress)
                // Karate's own per-feature summary, which the JUnit tree replaces
                .outputConsoleSummary(false);
        // Scenarios reach JUnit as they finish, so the tree fills in while the suite runs.
        // Completion is signalled once parallel() has returned and the report writers have
        // flushed, and on failure too, so the stream cannot be left blocking.
        CompletableFuture
                .supplyAsync(() -> builder.parallel(THREADS))
                .whenComplete((result, error) -> bridge.complete(result));
        return new StreamingTestIterator(events, true, EVENT_TIMEOUT_MINUTES).stream();
    }

    // The suite's commit: set by the image build or CI, otherwise read from the checkout.
    static String commit() {
        String given = System.getenv("SUITE_COMMIT");
        if (given != null && !given.isBlank()) {
            return given.substring(0, Math.min(SHORT_SHA, given.length()));
        }

        Process git = null;
        try {
            // --exclude=* leaves tags out, so it prints the hash, plus -dirty for local edits
            git = new ProcessBuilder("git", "describe", "--always", "--dirty", "--exclude=*", "--abbrev=" + SHORT_SHA)
                    .redirectError(ProcessBuilder.Redirect.DISCARD)
                    .start();
            if (git.waitFor(GIT_TIMEOUT_SECONDS, TimeUnit.SECONDS) && git.exitValue() == 0) {
                try (InputStream out = git.getInputStream()) {
                    String sha = new String(out.readAllBytes(), StandardCharsets.UTF_8).trim();
                    if (!sha.isEmpty()) {
                        return sha;
                    }
                }
            }
        } catch (IOException e) {
            // no git or no checkout, e.g. a copy of the suite without its history
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        } finally {
            if (git != null) {
                git.destroy();
            }
        }

        return "unknown";
    }

    static String firstSet(String... values) {
        for (String value : values) {
            if (value != null && !value.isBlank()) {
                return value;
            }
        }

        return null;
    }

    // A run's own --tags replace the ones set in code, so the exclusion is added to them,
    // unless the run asks for quarantined scenarios itself. Karate uses a JS-style expression
    // on its own and drops the other tags, so the exclusion goes into that expression too.
    static String excludeQuarantined(String options) {
        if (options == null || options.contains("@quarantine")) {
            return options;
        }

        List<String> tokens = new ArrayList<>(io.karatelabs.process.ProcessBuilder.tokenize(options));
        boolean tagged = false;
        for (int i = 0; i < tokens.size(); i++) {
            String token = tokens.get(i);
            if ((token.equals("--tags") || token.equals("-t")) && i + 1 < tokens.size()) {
                tagged = true;
                i++;
                tokens.set(i, excludeFromExpression(tokens.get(i)));
            } else if (token.startsWith("--tags=") || token.startsWith("-t=")) {
                tagged = true;
                int value = token.indexOf('=') + 1;
                tokens.set(i, token.substring(0, value) + excludeFromExpression(token.substring(value)));
            }
        }
        if (!tagged) {
            return options;
        }

        tokens.add("--tags");
        tokens.add(NOT_QUARANTINED);
        return String.join(" ", tokens.stream().map(ApiTest::quote).toList());
    }

    private static String excludeFromExpression(String tags) {
        return tags.contains("(") ? "(" + tags + ")&&not('@quarantine')" : tags;
    }

    // Quotes a token for Karate's tokenizer when it holds whitespace or quotes
    private static String quote(String token) {
        if (!token.matches(".*[\\s'\"\\\\].*")) {
            return token;
        }

        return "\"" + token.replace("\\", "\\\\").replace("\"", "\\\"") + "\"";
    }

    static List<String> testPaths() {
        return Files.isDirectory(Path.of(CUSTOM_TESTS)) ? List.of(TESTS, CUSTOM_TESTS) : List.of(TESTS);
    }

    // Whether a run with these Karate options includes custom-tests. Naming no path runs the defaults.
    static boolean runsCustomTests(String options) {
        if (!testPaths().contains(CUSTOM_TESTS)) {
            return false;
        }

        List<String> named = namedPaths(options);
        return named.isEmpty() || named.stream().anyMatch(path -> path.contains(CUSTOM_TESTS));
    }

    // The paths in Karate options: every token that is not a flag or a flag's value.
    private static List<String> namedPaths(String options) {
        List<String> paths = new ArrayList<>();
        if (options == null || options.isBlank()) {
            return paths;
        }

        List<String> tokens = io.karatelabs.process.ProcessBuilder.tokenize(options);
        for (int i = 0; i < tokens.size(); i++) {
            String token = tokens.get(i);
            if (token.startsWith("-")) {
                // --flag=value carries its own value
                if (!token.contains("=")) {
                    i++;
                }
            } else {
                paths.add(token);
            }
        }

        return paths;
    }

    // A feature without a lane would run unbounded next to everything else, and a misspelt one
    // would quietly become a lane of its own, so either stops the run before it starts.
    // Reads the copies on the classpath, which are what Karate runs, with Karate's own parser.
    // custom-tests is only checked when the run includes it, so a bad one never blocks cleanup.
    static void checkLanes(String options) throws IOException, URISyntaxException {
        List<Path> files = new ArrayList<>();
        // Inside the single jar the features are not files; CI checks the source before it is built.
        java.net.URI tests = ApiTest.class.getResource("/iomete/tests").toURI();
        if ("file".equals(tests.getScheme())) {
            files.addAll(features(Path.of(tests)));
        }
        if (runsCustomTests(options)) {
            files.addAll(features(Path.of(CUSTOM_TESTS)));
        }

        List<String> problems = new ArrayList<>();

        for (Path file : files) {
            Feature feature = Feature.read(file.toFile());
            if (tagNames(feature.getTags()).contains("ignore")) {
                continue;
            }

            List<String> featureLanes = lockValues(feature.getTags());
            List<String> lanes = new ArrayList<>(featureLanes);
            for (FeatureSection section : feature.getSections()) {
                lanes.addAll(lockValues(section.isOutline()
                        ? section.getScenarioOutline().getTags()
                        : section.getScenario().getTags()));
            }

            String name = feature.getPackageQualifiedName();
            if (featureLanes.isEmpty()) {
                problems.add(name + ": no feature-level @lock tag");
            }
            if (!LANES.containsAll(lanes)) {
                problems.add(name + ": @lock=" + String.join(",", lanes) + " is not one of " + LANES);
            }
        }

        if (!problems.isEmpty()) {
            throw new IllegalStateException("every test feature needs a feature-level @lock tag naming its lanes (see AGENTS.md):\n  "
                    + String.join("\n  ", problems));
        }
    }

    private static List<Path> features(Path root) throws IOException {
        try (Stream<Path> walk = Files.walk(root)) {
            return walk.filter(path -> path.toString().endsWith(".feature")).sorted().toList();
        }
    }

    private static List<String> lockValues(List<Tag> tags) {
        List<String> values = new ArrayList<>();
        if (tags == null) {
            return values;
        }

        for (Tag tag : tags) {
            if ("lock".equals(tag.getName())) {
                values.addAll(tag.getValues());
            }
        }

        return values;
    }

    private static List<String> tagNames(List<Tag> tags) {
        return tags == null ? List.of() : tags.stream().map(Tag::getName).toList();
    }

    // Names the scenario as it starts and again with its outcome and how far the run is
    // ([done/total]), so the run log is more than a stream of requests and a scenario that
    // polls for minutes cannot be mistaken for a hang.
    static boolean logProgress(RunEvent event) {
        try {
            if (event instanceof SuiteRunEvent suiteEvent) {
                if (suiteEvent.type() == RunEventType.SUITE_ENTER) {
                    TRACKER.start(suiteEvent.source());
                    PROGRESS.info(TRACKER.plan());
                } else if (suiteEvent.result() != null) {
                    PROGRESS.info(ProgressTracker.summary(suiteEvent.result()));
                }
            } else if (event instanceof ScenarioRunEvent scenarioEvent) {
                Map<String, Object> data = scenarioEvent.toJson();
                // a feature reached through karate.call, which is part of its caller's scenario
                if (!Integer.valueOf(0).equals(data.get("callDepth"))) {
                    return true;
                }
                String label = data.get("feature") + " | " + data.get("name");
                ScenarioResult result = scenarioEvent.result();
                if (result == null) {
                    TRACKER.scenarioStarted(scenarioEvent.source().getScenario());
                    PROGRESS.info(">> RUN  {}", label);
                } else {
                    String outcome = result.isFailed() ? "FAIL" : result.isSkipped() ? "SKIP" : "PASS";
                    // counted and logged together, so the counters come out in order
                    synchronized (TRACKER) {
                        String counter = TRACKER.scenarioFinished(scenarioEvent.source().getScenario());
                        PROGRESS.info("<< {} {} {} ({} ms)", outcome, counter, label, result.getDurationMillis());
                    }
                }
            }
        } catch (Exception e) {
            // progress reporting must never be what fails a run
            PROGRESS.warn("could not log scenario progress: {}", e.toString());
        }
        // never veto a scenario
        return true;
    }

    // The admin token's name carries the run id, so a finished run has to remove its own or
    // they pile up on the target. Doing it here rather than as a separate `make` target keeps
    // it in the SAME JVM that minted it, so there is no run id to hand across processes, and
    // saves a second Maven start-up on every CI run.
    //
    // Runs after failures too, but NOT when the JVM is killed. A killed run's token goes when
    // `make cleanup` runs for its id, since each teardown JVM mints and revokes the same name.
    @AfterAll
    static void revokeRunToken() {
        try {
            Runner.runFeature("classpath:iomete/helpers/user/revoke-run-token.feature", null);
        } catch (Exception e) {
            // teardown must never be what fails a run
            System.out.println("could not revoke this run's token: " + e);
        }
    }
}
