import Foundation

enum Planner {
  static func body(_ input: String) throws -> Data {
    func choice(_ values: [String]) -> [String: Any] {
      ["type": ["string", "null"], "enum": (values as [Any]) + [NSNull()]]
    }
    let schema: [String: Any] = [
      "type": "object", "additionalProperties": false,
      "properties": [
        "plot": choice(["line", "bar"]),
        "legend": choice(["left", "right", "top", "bottom", "hidden"]),
      ],
      "required": ["plot", "legend"],
    ]
    let request: [String: Any] = [
      "model": "gpt-6.1-terra", "store": false, "reasoning": ["effort": "low"],
      "instructions": """
      Edit a sample chart. Input contains the current chart and one instruction.
      Set only properties the user requests. Use null for unchanged properties.
      Prefer the last correction. If unclear or unrelated, return both null.
      """,
      "input": input,
      "text": [
        "format": [
          "type": "json_schema", "name": "chart_action",
          "strict": true, "schema": schema,
        ]
      ],
    ]
    return try JSONSerialization.data(withJSONObject: request)
  }

  static func parse(_ data: Data) -> String? {
    guard let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      response["status"] as? String == "completed",
      let items = response["output"] as? [[String: Any]]
    else { return nil }
    for item in items where item["type"] as? String == "message" {
      guard let parts = item["content"] as? [[String: Any]] else { continue }
      for part in parts where part["type"] as? String == "output_text" {
        return part["text"] as? String
      }
    }
    return nil
  }

  static func run() async {
    guard let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"],
      let input = readLine(), !input.isEmpty
    else { return }
    do {
      var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
      request.httpMethod = "POST"
      request.timeoutInterval = 20
      request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try body(input)
      let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
      guard (response as? HTTPURLResponse)?.statusCode == 200, let action = parse(data) else {
        emit("error", "Model unavailable. Check API access or use local mode.")
        return
      }
      emit("plan", action)
    } catch { emit("error", "Couldn’t reach the model. Try local mode.") }
  }

  static func check() {
    let data = try! body("Move it right")
    let request = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    precondition(request["store"] as? Bool == false)
    let response =
      #"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","content":[{"type":"output_text","text":"{\"plot\":\"bar\",\"legend\":null}"}]}]}"#
    precondition(parse(Data(response.utf8)) == #"{"plot":"bar","legend":null}"#)
    precondition(
      parse(Data(response.replacingOccurrences(of: "completed", with: "incomplete").utf8)) == nil)
  }
}
