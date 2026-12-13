import Foundation
import SpeclyCore
import SpeclyScript
import Testing

@Suite("SpeclyScript — QuickJS-NG + Chai Engine")
struct ScriptRunnerTests {

    @Test("Pre-request script mutates headers, URL, body, and sets environment variable")
    func prerequestMutationsAndEnvironment() async {
        let runner = ScriptRunner()
        let initialRequest = ResolvedRequest(
            method: "POST",
            url: "https://api.example.com/v1/orders",
            headers: [
                HTTPHeader("X-Old", "drop-me"),
                HTTPHeader("X-Trace", "initial"),
            ],
            body: .json(#"{"item":"book"}"#)
        )
        let context = ScriptContext(
            phase: .prerequest,
            environment: ["region": "us-east"],
            request: ScriptRequestSnapshot(resolved: initialRequest)
        )

        let script = """
        const region = pm.environment.get("region");
        pm.environment.set("nonce", "req-99");
        pm.request.headers.upsert({ key: "X-Trace", value: "updated-" + region });
        pm.request.headers.add("X-Region", region);
        pm.request.headers.remove("x-old");
        pm.request.url = pm.request.url + "?region=" + region;
        pm.request.body = JSON.stringify({ item: "book", region: region });
        """

        let result = await runner.run(source: script, context: context)
        #expect(result.scriptError == nil)
        #expect(result.variableChanges == [
            ScriptVariableChange(scope: .environment, key: "nonce", value: "req-99"),
        ])
        #expect(result.requestMutations.headerRemovals == ["x-old"])
        #expect(result.requestMutations.headerUpserts.contains(HTTPHeader("X-Trace", "updated-us-east")))
        #expect(result.requestMutations.headerUpserts.contains(HTTPHeader("X-Region", "us-east")))
        #expect(result.requestMutations.urlOverride == "https://api.example.com/v1/orders?region=us-east")
        #expect(result.requestMutations.bodyOverride == #"{"item":"book","region":"us-east"}"#)

        let mutated = result.requestMutations.applying(to: initialRequest)
        #expect(mutated.url == "https://api.example.com/v1/orders?region=us-east")
        #expect(!mutated.headers.contains(named: "X-Old"))
        #expect(mutated.headers.first(named: "X-Trace") == "updated-us-east")
        #expect(mutated.headers.first(named: "X-Region") == "us-east")
        #expect(mutated.body == .json(#"{"item":"book","region":"us-east"}"#))
    }

    @Test("Post-response script runs passing and failing pm.test + Chai assertions with response helpers")
    func postResponseTestsAndChaiAssertions() async {
        let runner = ScriptRunner()
        let context = ScriptContext(
            phase: .test,
            request: ScriptRequestSnapshot(method: "GET", url: "https://api.example.com/users/42"),
            response: ScriptResponseSnapshot(
                status: 200,
                statusText: "OK",
                headers: [
                    HTTPHeader("Content-Type", "application/json; charset=utf-8"),
                    HTTPHeader("X-Request-Id", "req-42"),
                ],
                body: #"{"id":42,"name":"Ada","roles":["admin","editor"]}"#,
                responseTimeMs: 37.5
            )
        )

        let script = """
        pm.test("Status is 200", () => {
          pm.response.to.have.status(200);
          pm.expect(pm.response.code).to.equal(200);
          pm.expect(pm.response.status).to.equal("OK");
          pm.expect(pm.response.responseTime).to.be.below(100);
        });

        pm.test("JSON payload and headers match", () => {
          pm.expect(pm.response.headers.has("x-request-id")).to.equal(true);
          pm.expect(pm.response.headers.get("X-Request-Id")).to.equal("req-42");
          pm.expect(pm.response.text()).to.include("Ada");
          const body = pm.response.json();
          pm.expect(body.id).to.equal(42);
          pm.expect(body.roles).to.include("admin");
        });

        pm.test("Intentional failure reports Chai message", () => {
          const body = pm.response.json();
          pm.expect(body.name).to.equal("Grace");
        });
        """

        let result = await runner.run(source: script, context: context)
        #expect(result.scriptError == nil)
        #expect(result.tests.count == 3)
        #expect(result.passedCount == 2)
        #expect(result.failedCount == 1)
        #expect(result.allPassed == false)

        #expect(result.tests[0].name == "Status is 200")
        #expect(result.tests[0].passed == true)
        #expect(result.tests[0].error == nil)

        #expect(result.tests[1].name == "JSON payload and headers match")
        #expect(result.tests[1].passed == true)

        #expect(result.tests[2].name == "Intentional failure reports Chai message")
        #expect(result.tests[2].passed == false)
        let failureMessage = result.tests[2].error ?? ""
        #expect(failureMessage.contains("Ada"))
        #expect(failureMessage.contains("Grace"))
    }

    @Test("Environment, collectionVariables, and local variables get/set/unset/has tracking")
    func variableChangeTracking() async {
        let runner = ScriptRunner()
        let context = ScriptContext(
            phase: .test,
            environment: ["oldKey": "bye", "shared": "from-env"],
            collectionVariables: ["base": "v1", "shared": "from-col"],
            localVariables: ["temp": "initial"]
        )

        let script = """
        pm.test("Initial lookups follow precedence", () => {
          pm.expect(pm.environment.has("oldKey")).to.equal(true);
          pm.expect(pm.collectionVariables.has("base")).to.equal(true);
          pm.expect(pm.variables.has("shared")).to.equal(true);
          pm.expect(pm.variables.get("shared")).to.equal("from-env");
          pm.expect(pm.variables.get("base")).to.equal("v1");
        });

        pm.environment.set("token", "secret-123");
        pm.environment.unset("oldKey");
        pm.collectionVariables.set("cursor", "page-2");
        pm.variables.set("localOnly", "hello");

        pm.test("Mutations are visible immediately in the same script", () => {
          pm.expect(pm.environment.get("token")).to.equal("secret-123");
          pm.expect(pm.environment.has("oldKey")).to.equal(false);
          pm.expect(pm.collectionVariables.get("cursor")).to.equal("page-2");
          pm.expect(pm.variables.get("localOnly")).to.equal("hello");
        });
        """

        let result = await runner.run(source: script, context: context)
        #expect(result.scriptError == nil)
        #expect(result.allPassed == true)
        #expect(result.tests.count == 2)
        #expect(result.variableChanges == [
            ScriptVariableChange(scope: .environment, key: "token", value: "secret-123"),
            ScriptVariableChange(scope: .environment, key: "oldKey", value: nil),
            ScriptVariableChange(scope: .collection, key: "cursor", value: "page-2"),
            ScriptVariableChange(scope: .local, key: "localOnly", value: "hello"),
        ])
    }

    @Test("console.log, warn, and error capture structured log entries")
    func consoleLogCapture() async {
        let runner = ScriptRunner()
        let context = ScriptContext(phase: .test)

        let script = """
        console.log("hello", 42, { ok: true });
        console.info("info line");
        console.warn("slow response");
        console.error("missing field");
        """

        let result = await runner.run(source: script, context: context)
        #expect(result.scriptError == nil)
        #expect(result.logs == [
            ScriptLogEntry(level: .log, message: #"hello 42 {"ok":true}"#),
            ScriptLogEntry(level: .info, message: "info line"),
            ScriptLogEntry(level: .warn, message: "slow response"),
            ScriptLogEntry(level: .error, message: "missing field"),
        ])
    }

    @Test("specly.* alias has full parity with pm.*")
    func speclyAliasParity() async {
        let runner = ScriptRunner()
        let context = ScriptContext(
            phase: .test,
            environment: ["apiVersion": "2"],
            request: ScriptRequestSnapshot(
                method: "GET",
                url: "https://api.example.com/health",
                headers: [HTTPHeader("X-Client", "Specly")]
            ),
            response: ScriptResponseSnapshot(
                status: 200,
                statusText: "OK",
                headers: [HTTPHeader("Content-Type", "application/json")],
                body: #"{"ok":true,"version":2}"#,
                responseTimeMs: 12
            )
        )

        let script = """
        specly.test("specly === pm and assertions work", () => {
          specly.expect(specly).to.equal(pm);
          specly.response.to.have.status(200);
          specly.expect(specly.request.headers.get("x-client")).to.equal("Specly");
          specly.expect(specly.environment.get("apiVersion")).to.equal("2");
          specly.expect(specly.response.json().ok).to.equal(true);
        });
        specly.environment.set("checked", "yes");
        specly.collectionVariables.set("lastStatus", specly.response.code);
        """

        let result = await runner.run(source: script, context: context)
        #expect(result.scriptError == nil)
        #expect(result.allPassed == true)
        #expect(result.tests.count == 1)
        #expect(result.variableChanges == [
            ScriptVariableChange(scope: .environment, key: "checked", value: "yes"),
            ScriptVariableChange(scope: .collection, key: "lastStatus", value: "200"),
        ])
    }

    @Test("Ordered runAll chains collection -> folder -> request and skips disabled scripts")
    func orderedChainingSkipsDisabled() async {
        let runner = ScriptRunner()
        let scripts = [
            Script(listen: .prerequest, enabled: true, exec: [
                #"pm.environment.set("step", "collection");"#,
                #"pm.request.headers.upsert("X-Chain", "col");"#,
            ]),
            Script(listen: .prerequest, enabled: false, exec: [
                #"pm.environment.set("step", "disabled-should-not-run");"#,
            ]),
            Script(listen: .prerequest, enabled: true, exec: [
                #"const prev = pm.environment.get("step");"#,
                #"pm.environment.set("step", prev + "->request");"#,
                #"pm.request.headers.upsert("X-Chain", pm.request.headers.get("X-Chain") + "+req");"#,
            ]),
            Script(listen: .test, enabled: true, exec: [
                #"pm.environment.set("wrongPhase", "no");"#,
            ]),
        ]

        let context = ScriptContext(
            phase: .prerequest,
            request: ScriptRequestSnapshot(method: "GET", url: "https://example.com")
        )
        let result = await runner.runAll(scripts, context: context)
        #expect(result.scriptError == nil)
        #expect(result.variableChanges == [
            ScriptVariableChange(scope: .environment, key: "step", value: "collection"),
            ScriptVariableChange(scope: .environment, key: "step", value: "collection->request"),
        ])
        #expect(result.requestMutations.headerUpserts == [HTTPHeader("X-Chain", "col+req")])
    }

    @Test("Sandbox aborts infinite loop within timeLimitMs and recovers for next run")
    func infiniteLoopTimeoutAndRecovery() async {
        let runner = ScriptRunner(memoryLimitBytes: 32 * 1024 * 1024, timeLimitMs: 80)
        let context = ScriptContext(phase: .test)

        let started = ContinuousClock.now
        let timedOut = await runner.run(source: "while (true) {}", context: context)
        let elapsed = ContinuousClock.now - started
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0

        #expect(timedOut.scriptError != nil)
        #expect(timedOut.scriptError?.localizedCaseInsensitiveContains("timed out") == true)
        // Must abort promptly (well under 2 seconds, never hang the test runner).
        #expect(elapsedMs < 2000)

        // Next run on the same runner must recover cleanly.
        let followUp = await runner.run(
            source: #"pm.test("still alive", () => pm.expect(1 + 1).to.equal(2));"#,
            context: context
        )
        #expect(followUp.scriptError == nil)
        #expect(followUp.allPassed == true)
        #expect(followUp.passedCount == 1)
    }

    @Test("Sandbox enforces hard memory limit and recovers for next run")
    func memoryLimitAndRecovery() async {
        let runner = ScriptRunner(memoryLimitBytes: 16 * 1024 * 1024, timeLimitMs: 1000)
        let context = ScriptContext(phase: .test)

        let oom = await runner.run(
            source: """
            const chunks = [];
            for (let i = 0; i < 64; i++) {
              chunks.push("x".repeat(1024 * 1024));
            }
            """,
            context: context
        )
        #expect(oom.scriptError != nil)
        #expect(oom.scriptError?.localizedCaseInsensitiveContains("memory") == true)

        let recovered = await runner.run(
            source: #"pm.test("recovered after oom", () => pm.expect("ok").to.equal("ok"));"#,
            context: context
        )
        #expect(recovered.scriptError == nil)
        #expect(recovered.allPassed == true)
    }

    @Test("Consecutive runs declaring top-level const x = 1 do not collide")
    func consecutiveRunsDoNotCollide() async {
        let runner = ScriptRunner()
        let context = ScriptContext(phase: .test)

        let first = await runner.run(
            source: """
            const x = 1;
            let y = "a";
            pm.test("first run", () => pm.expect(x).to.equal(1));
            """,
            context: context
        )
        let second = await runner.run(
            source: """
            const x = 1;
            let y = "b";
            pm.test("second run", () => {
              pm.expect(x).to.equal(1);
              pm.expect(y).to.equal("b");
            });
            """,
            context: context
        )

        #expect(first.scriptError == nil)
        #expect(first.allPassed == true)
        #expect(second.scriptError == nil)
        #expect(second.allPassed == true)
    }

    @Test("Request mutations are ignored in test phase (read-only)")
    func requestIsReadOnlyInTestPhase() async {
        let runner = ScriptRunner()
        let context = ScriptContext(
            phase: .test,
            request: ScriptRequestSnapshot(
                method: "GET",
                url: "https://example.com/items",
                headers: [HTTPHeader("Accept", "application/json")]
            ),
            response: ScriptResponseSnapshot(status: 200, body: "{}")
        )

        let result = await runner.run(
            source: """
            pm.request.url = "https://mutated.example.com";
            pm.request.headers.upsert("X-Mutated", "nope");
            pm.test("request stayed unchanged", () => {
              pm.expect(pm.request.url).to.equal("https://example.com/items");
              pm.expect(pm.request.headers.has("X-Mutated")).to.equal(false);
            });
            """,
            context: context
        )

        #expect(result.scriptError == nil)
        #expect(result.allPassed == true)
        #expect(result.requestMutations.isEmpty == true)
    }

    @Test("Secret-like variable redaction heuristic")
    func secretRedactionHeuristic() {
        #expect(ScriptSecretRedaction.isSecretLike("token") == true)
        #expect(ScriptSecretRedaction.isSecretLike("access_token") == true)
        #expect(ScriptSecretRedaction.isSecretLike("apiKey") == true)
        #expect(ScriptSecretRedaction.isSecretLike("clientSecret") == true)
        #expect(ScriptSecretRedaction.isSecretLike("password") == true)
        #expect(ScriptSecretRedaction.isSecretLike("userId") == false)
        #expect(ScriptSecretRedaction.isSecretLike("username") == false)
        #expect(ScriptSecretRedaction.isSecretLike("page") == false)
    }
}
