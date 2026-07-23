#!/usr/bin/env nextflow

/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    IMPORT FUNCTIONS / MODULES / SUBWORKFLOWS / WORKFLOWS
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/

include { MULTIQC } from './modules/nf-core/multiqc/main'

include { BAM_PRS                 } from './subworkflows/UMCUGenetics/bam_prs/main'
include { VCF_PRS_SCORE           } from './subworkflows/UMCUGenetics/vcf_prs_score/main'
include { PIPELINE_INITIALISATION } from './subworkflows/local/utils_nfcore_prs_pipeline'
include { PIPELINE_COMPLETION     } from './subworkflows/local/utils_nfcore_prs_pipeline'

include { paramsSummaryMap       } from 'plugin/nf-schema'
include { paramsSummaryMultiqc   } from './subworkflows/nf-core/utils_nfcore_pipeline'
include { softwareVersionsToYAML } from './subworkflows/nf-core/utils_nfcore_pipeline'
include { methodsDescriptionText } from './subworkflows/local/utils_nfcore_prs_pipeline'


/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    RUN MAIN WORKFLOW
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/

workflow CALC_SCORES_ONLY {
    //
    // Entry Point: calculate only PRS scores for the given vcf files and model
    //
    def model_id = file(params.normalised_model).getSimpleName()

    ch_normalised_model = channel.fromPath("${params.normalised_model}")
        .map { path -> [ [id: model_id], path ] }

    ch_vcf = channel.fromPath("${params.input}/*.vcf.gz")
        .map { vcf ->
            [ [id: vcf.getSimpleName(), model_id: model_id, mu: params.model_mu, sd: params.model_sd ], vcf ] }


    VCF_PRS_SCORE(ch_vcf, ch_normalised_model)
}

workflow {
	//
	// SUBWORKFLOW: Run initialisation tasks
	//
	PIPELINE_INITIALISATION(
		params.version,
		params.validate_params,
		params.monochrome_logs,
		args,
		params.outdir,
		params.input,
	)

	//
	//
	// WORKFLOW: Run main workflow
	//
	BAM_PRS(PIPELINE_INITIALISATION.out.samplesheet)


    //
    // Collate and save software versions
    //
    def topic_versions = channel.topic("versions")
        .distinct()
        .branch { entry ->
            versions_file: entry instanceof Path
            versions_tuple: true
        }

    def topic_versions_string = topic_versions.versions_tuple
        .map { process, tool, version ->
            [ process[process.lastIndexOf(':')+1..-1], "  ${tool}: ${version}" ]
        }
        .groupTuple(by: 0)
        .map { process, tool_versions ->
            tool_versions.unique().sort()
            "${process}:\n${tool_versions.join('\n')}"
        }

    ch_collated_versions = softwareVersionsToYAML(topic_versions.versions_file)
        .mix(topic_versions_string)
        .collectFile(
            storeDir: "${params.outdir}/pipeline_info",
            name: 'prs_software_mqc_versions.yml',
            sort: true,
            newLine: true
        )

    //
    //
    // MULTIQC
    //
    ch_multiqc_files = Channel.empty()

    ch_multiqc_config = Channel
        .fromPath("$projectDir/assets/multiqc_config.yml", checkIfExists: true)
    ch_multiqc_custom_config = params.multiqc_config ?
        Channel.fromPath(params.multiqc_config, checkIfExists: true) :
        Channel.empty()
    ch_multiqc_logo = params.multiqc_logo ?
        Channel.fromPath(params.multiqc_logo, checkIfExists: true) :
        Channel.empty()

    summary_params      = paramsSummaryMap(
        workflow, parameters_schema: "nextflow_schema.json")
    ch_workflow_summary = Channel.value(paramsSummaryMultiqc(summary_params))
    ch_multiqc_files = ch_multiqc_files.mix(
        ch_workflow_summary.collectFile(name: 'workflow_summary_mqc.yaml'))
    ch_multiqc_files = ch_multiqc_files.mix(ch_collated_versions)
    ch_multiqc_files = ch_multiqc_files.mix(BAM_PRS.out.PRS_mqc)
    MULTIQC (
        ch_multiqc_files.collect(),
        ch_multiqc_config.toList(),
        ch_multiqc_custom_config.toList(),
        ch_multiqc_logo.toList(),
        [],
        []
    )

	//
	// SUBWORKFLOW: Run completion tasks
	//
	PIPELINE_COMPLETION(
		params.email,
		params.email_on_fail,
		params.plaintext_email,
		params.outdir,
		params.monochrome_logs,
		MULTIQC.out.report.toList()
	)
}
