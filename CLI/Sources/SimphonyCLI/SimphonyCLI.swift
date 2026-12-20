import ArgumentParser

@main
struct SimphonyCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "simphony",
        abstract: "Orchestrate your Swift Testing tests across Apple simulator runtimes.",
        version: "0.3.0",
        subcommands: [
            TestCommand.self,
            PlanCommand.self,
            DoctorCommand.self,
        ]
    )
}
